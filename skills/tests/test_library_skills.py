import json
import unittest
from pathlib import Path


SKILLS = Path(__file__).resolve().parents[1]
REFERENCE = "../references/library-writes.md"
RESOURCE = "lightroom://skills/library-writes"
LIBRARY = {
    "photo-culling": ("get_culling_board", "flag_revisions", "pickStatus"),
    "catalog-cleanup": ("audit_catalog", "next_offset", "get_collection_photos"),
    "photo-keywording": ("list_keywords", "create_missing: false", "keywordPaths"),
}
DELIVERY = {
    "client-proofing": ("on_existing: \"skip\"", "include_manifest: true", "preview_favorites",
                        "missing, ambiguous or uncertain", "explicit approval", "approved_photo_ids"),
    "export-quality-control": ('@mskalski/lightroom-mcp/dist/index.js" verify-export proof.json',
                               'bundle/server/dist/index.js" verify-export proof.json',
                               "exiftool_unavailable", "not_checked", "Hold delivery",
                               "without coordinates", "Exit 1", "invalid input"),
}
EDITING = {
    "wedding-workflow": ("lighting", "representative", "scope: \"selection\"", "get_operation_status"),
    "real-estate-editing": ("upright.full_frame_guides", "no lens corrections", "create_develop_snapshot",
                            "set_upright_guides", "guidedCorrection"),
    "reference-style-matching": ("reference_path", "minus_reference", "variants", "expected_revision",
                                 "pre_edit_snapshot: true"),
}


class LibrarySkillTests(unittest.TestCase):
    def test_checkout_and_desktop_workflows_agree(self):
        manifest = json.loads((SKILLS.parent / "mcpb/manifest.json").read_text(encoding="utf-8"))
        prompts = {item["name"]: item for item in manifest["prompts"]}
        workflows = {**LIBRARY, **DELIVERY, **EDITING}
        self.assertEqual(set(prompts), {"raw-photo-lightroom-preset", *workflows})
        for name, steps in workflows.items():
            with self.subTest(name=name):
                folder = SKILLS / name
                source = (folder / "SKILL.md").read_text(encoding="utf-8")
                header, body = source.split("\n---\n", 1)
                self.assertEqual(header, f"---\nname: {name}\ndescription: {prompts[name]['description']}")
                if name in LIBRARY:
                    self.assertIn(f"]({REFERENCE})", body)
                    self.assertTrue((folder / REFERENCE).is_file())
                    steps += ('scope: "selection"', "explicit approval", "recovery")
                elif name in EDITING:
                    steps += ("get_catalog_info", "create_virtual_copies", "remove_photos_from_catalog",
                              "compare_edits", "preview_batch", "approve_batch", "apply_develop_snapshot",
                              "cached", 'render: "export"', "AI masks")
                else:
                    steps += ("Never upload, share or overwrite files", "GPS", "unmatched_renditions")
                self.assertEqual(body.strip().replace(REFERENCE, RESOURCE), prompts[name]["text"])
                for step in steps:
                    self.assertIn(step, body)
