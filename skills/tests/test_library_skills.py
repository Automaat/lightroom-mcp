import json
import unittest
from pathlib import Path


SKILLS = Path(__file__).resolve().parents[1]
REFERENCE = "../references/library-writes.md"
RESOURCE = "lightroom://skills/library-writes"
WORKFLOWS = {
    "photo-culling": ("get_culling_board", "flag_revisions", "pickStatus"),
    "catalog-cleanup": ("audit_catalog", "next_offset", "get_collection_photos"),
    "photo-keywording": ("list_keywords", "create_missing: false", "keywordPaths"),
}


class LibrarySkillTests(unittest.TestCase):
    def test_checkout_and_desktop_workflows_agree(self):
        manifest = json.loads((SKILLS.parent / "mcpb/manifest.json").read_text(encoding="utf-8"))
        prompts = {item["name"]: item for item in manifest["prompts"]}
        self.assertEqual(set(prompts), {"raw-photo-lightroom-preset", *WORKFLOWS})
        for name, steps in WORKFLOWS.items():
            with self.subTest(name=name):
                folder = SKILLS / name
                source = (folder / "SKILL.md").read_text(encoding="utf-8")
                header, body = source.split("\n---\n", 1)
                self.assertEqual(header, f"---\nname: {name}\ndescription: {prompts[name]['description']}")
                self.assertIn(f"]({REFERENCE})", body)
                self.assertTrue((folder / REFERENCE).is_file())
                self.assertEqual(body.strip().replace(REFERENCE, RESOURCE), prompts[name]["text"])
                for step in (*steps, 'scope: "selection"', "explicit approval", "recovery"):
                    self.assertIn(step, body)
