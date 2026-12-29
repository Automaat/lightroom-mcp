import { execFile } from "node:child_process";
import { dirname, isAbsolute } from "node:path";

// Keep the worker in the executable as well as npm and desktop packages.
// Only the fixed program goes on the command line. Paths travel over stdin.
const SETUP = String.raw`
import hashlib, io, json, math, os, signal, stat, sys

# Keep a deadline even if the CLI crashes or is killed during inference.
if hasattr(signal, "alarm"):
    signal.alarm(30)
else:
    import threading
    deadline = threading.Timer(30, os._exit, args=(124,))
    deadline.daemon = True
    deadline.start()

def read_local(path, limit):
    if not stat.S_ISREG(os.lstat(path).st_mode):
        raise ValueError()
    flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0)
    with os.fdopen(os.open(path, flags | getattr(os, "O_BINARY", 0)), "rb") as f:
        info = os.fstat(f.fileno())
        if not stat.S_ISREG(info.st_mode) or not 0 < info.st_size <= limit:
            raise ValueError()
        data = f.read(info.st_size + 1)
        if len(data) != info.st_size:
            raise ValueError()
        return data

def shape_of(node, limit):
    shape = node.shape
    if (node.type != "tensor(float)" or not 1 <= len(shape) <= 6 or
            not all(type(d) is int and d > 0 for d in shape) or math.prod(shape) > limit):
        raise ValueError()
    return shape

error = "model_unavailable"
try:
    model, digest, image, *extra = json.load(sys.stdin.buffer)
    data = read_local(model, 256 << 20)
    if hashlib.sha256(data).hexdigest() != digest:
        error = "integrity_mismatch"
        raise ValueError()

    error = "runtime_unavailable"
    import onnxruntime as ort
    ort.disable_telemetry_events()
    import numpy as np
    from PIL import Image

    error = "invalid_model"
    options = ort.SessionOptions()
    options.intra_op_num_threads = options.inter_op_num_threads = 1
    options.enable_cpu_mem_arena = False
    for name, size in sizes.items():
        options.add_free_dimension_override_by_name(name, size)
    session = ort.InferenceSession(data, options, providers=["CPUExecutionProvider"])
    del data
`;

const IMAGE = String.raw`
    source, = session.get_inputs()
    target, = session.get_outputs()
    n, c, h, w = shape_of(source, 3 * 1024 * 1024)
    if (n, c) != (1, 3) or max(h, w) > 1024:
        raise ValueError()
    shape = shape_of(target, 65536)

    error = "invalid_image"
    if extra:
        import base64
        raw = base64.b64decode(image, validate=True)
    else:
        raw = read_local(image, 8 << 20)
    with Image.open(io.BytesIO(raw), formats=["JPEG"]) as photo:
        if photo.width * photo.height > 16000000:
            raise ValueError()
        rgb = photo.convert("RGB").resize((w, h), Image.Resampling.BILINEAR)
        pixels = np.asarray(rgb, dtype=np.float32).transpose(2, 0, 1)[None] / 255.0

    feeds = {source.name: pixels}
`;

const CLIP = String.raw`
    import base64
    target, = session.get_outputs()
    shape = shape_of(target, 4096)
    if len(shape) != 2 or shape[0] != 1:
        raise ValueError()
    if image is not None:
        source, = session.get_inputs()
        if shape_of(source, 3 * 224 * 224) != [1, 3, 224, 224]:
            raise ValueError()
        error = "invalid_image"
        with Image.open(io.BytesIO(base64.b64decode(image, validate=True)), formats=["JPEG"]) as photo:
            w, h = photo.size
            if w * h > 16000000 or max(w, h) > 16 * min(w, h):
                raise ValueError()
            size = (w * 224 // min(w, h), h * 224 // min(w, h))
            resized = photo.convert("RGB").resize(size, Image.Resampling.BICUBIC)
            x, y = ((edge - 224) // 2 for edge in size)
            rgb = np.asarray(resized.crop((x, y, x + 224, y + 224)), dtype=np.float32) / 255.0
            rgb -= [0.48145466, 0.4578275, 0.40821073]
            rgb /= [0.26862954, 0.26130258, 0.27577711]
            feeds = {source.name: rgb.transpose(2, 0, 1)[None]}
    else:
        text, path, pin = extra
        error = "model_unavailable"
        raw = read_local(path, 8 << 20)
        if hashlib.sha256(raw).hexdigest() != pin:
            error = "integrity_mismatch"
            raise ValueError()
        error = "runtime_unavailable"
        from tokenizers import Tokenizer
        error = "invalid_model"
        tokenizer = Tokenizer.from_str(raw.decode("utf8"))
        tokenizer.enable_truncation(max_length=77)
        tokenizer.enable_padding(length=77, pad_id=49407, pad_token="<|endoftext|>")
        encoded = tokenizer.encode(text)
        if len(encoded.ids) != 77 or encoded.ids[0] != 49406 or encoded.ids[-1] != 49407:
            raise ValueError()
        feeds = {}
        for node in session.get_inputs():
            if node.type != "tensor(int64)" or node.shape != [1, 77]:
                raise ValueError()
            values = {"input_ids": encoded.ids, "attention_mask": encoded.attention_mask}[node.name]
            feeds[node.name] = np.asarray([values], dtype=np.int64)
        if "input_ids" not in feeds:
            raise ValueError()
`;

// Dimension names in Hugging Face CLIP exports. Fixed graphs ignore them.
const CLIP_SIZES = { batch_size: 1, num_channels: 3, height: 224, width: 224, sequence_length: 77 };

const RUN = String.raw`
    error = "inference_failed"
    result, = session.run([target.name], feeds)
    if list(result.shape) != shape or not np.isfinite(result).all():
        raise ValueError()
    print(json.dumps(dict(shape=shape, values=result.flatten().tolist()), allow_nan=False))
except Exception:
    print(json.dumps(error))
`;

interface Request {
  allowProcessing: boolean;
  python?: string;
  model: string;
  sha256: string;
  image: string;
}

type Report =
  | { ok: true; sha256: string; shape: number[]; values: number[] }
  | { ok: false; error: string };

export function localPath(path: string) {
  return isAbsolute(path) && !path.includes("\0") && !/^[\\/]{2}/.test(path) &&
    (process.platform !== "win32" || /^[a-z]:[\\/]/i.test(path));
}

function numbers(value: unknown): value is number[] {
  return Array.isArray(value) && value.every(Number.isFinite);
}

function parseOutput(stdout: string, sha256: string): Report {
  const result: unknown = JSON.parse(stdout);
  if (typeof result === "string" &&
      ["model_unavailable", "integrity_mismatch", "runtime_unavailable", "invalid_model",
        "invalid_image", "inference_failed"].includes(result)) return { ok: false, error: result };
  const { shape, values } = result as Record<string, unknown>;
  if (!numbers(shape) || !shape.length || shape.length > 6 ||
      !shape.every(d => Number.isSafeInteger(d) && d > 0) ||
      !numbers(values) || values.length > 65536 ||
      shape.reduce((a, b) => a * b, 1) !== values.length) throw new Error("Invalid inference response");
  return { ok: true, sha256, shape, values };
}

/** Run one approved inference in a disposable process. No shell, model cache or PATH lookup. */
export async function inferImage(request: Request, signal: AbortSignal): Promise<Report> {
  const { allowProcessing, python, model, image, sha256 } = request;
  if (allowProcessing !== true) return { ok: false, error: "processing_disabled" };
  if (signal.aborted) return { ok: false, error: "cancelled" };
  if (!python || !localPath(python)) return { ok: false, error: "runtime_unavailable" };
  if (!localPath(model) || !localPath(image) || !/^[a-f0-9]{64}$/i.test(sha256)) {
    return { ok: false, error: "invalid_request" };
  }

  const digest = sha256.toLowerCase();
  return run(python, IMAGE, [model, digest, image], signal);
}

export function inferFocus(python: string, model: string, digest: string, jpeg: string, signal: AbortSignal) {
  return run(python, IMAGE, [model, digest, jpeg, "preview"], signal);
}

export function inferClip(python: string, model: string, digest: string,
  input: { jpeg: string } | { text: string; tokenizer: string; pin: string }, signal: AbortSignal) {
  const args: WorkerArgs = "jpeg" in input ? [model, digest, input.jpeg]
    : [model, digest, null, input.text, input.tokenizer, input.pin];
  return run(python, CLIP, args, signal, CLIP_SIZES);
}

type WorkerArgs = [string, string, ...(string | null)[]];

function run(python: string, program: string, args: WorkerArgs, signal: AbortSignal,
  sizes: Record<string, number> = {}): Promise<Report> {
  if (signal.aborted) return Promise.resolve({ ok: false, error: "cancelled" });
  return new Promise<Report>((resolve) => {
    const child = execFile(python, ["-I", "-B", "-c", `sizes = ${JSON.stringify(sizes)}\n` + SETUP + program + RUN], {
      cwd: dirname(python), windowsHide: true, encoding: "utf8", maxBuffer: 2 << 20,
      env: {
        SystemRoot: process.env.SystemRoot, ORT_DISABLE_TELEMETRY: "1",
        OMP_NUM_THREADS: "1", OPENBLAS_NUM_THREADS: "1", MKL_NUM_THREADS: "1",
      },
    }, (err, stdout) => {
      clearTimeout(timer);
      signal.removeEventListener("abort", cancel);
      if (signal.aborted) return resolve({ ok: false, error: "cancelled" });
      if (timedOut || err?.signal === "SIGALRM" || err?.code === 124) {
        return resolve({ ok: false, error: "timeout" });
      }
      if (err) return resolve({ ok: false, error: "runtime_unavailable" });
      try {
        resolve(parseOutput(stdout, args[1]));
      } catch {
        resolve({ ok: false, error: "inference_failed" });
      }
    });
    const cancel = () => child.kill("SIGKILL");
    let timedOut = false;
    const timer = setTimeout(() => { timedOut = true; cancel(); }, 30_000);
    signal.addEventListener("abort", cancel, { once: true });
    // The interpreter may fail before reading stdin.
    child.stdin?.on("error", () => child.kill("SIGKILL"));
    child.stdin?.end(JSON.stringify(args));
  }).catch(() => ({ ok: false, error: "runtime_unavailable" }));
}
