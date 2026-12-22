import unittest
from unittest.mock import patch

from shoppingassistantservice import app


class AssistantTest(unittest.TestCase):
    @patch("shoppingassistantservice.runtime")
    def test_catalog_and_image(self, runtime):
        runtime.return_value.converse.return_value = {
            "output": {"message": {"content": [{"text": "Try [A1] [unknown]"}]}}}
        data = {"products": [{"id": "A1"}], "message": "Find a gift"}
        for image in ("", "data:image/png;base64,iVBORw0KGgo="):
            response = app.test_client().post("/", json={**data, "image": image})
            self.assertEqual(response.json["content"].strip(), "Try [A1]")
            blocks = runtime.return_value.converse.call_args.kwargs["messages"][0]["content"]
            self.assertIn("A1", blocks[-1]["text"])
            if image:
                self.assertEqual(blocks[0]["image"]["format"], "png")

    @patch("shoppingassistantservice.runtime")
    def test_invalid_input(self, runtime):
        for data in ({}, {"products": [{"id": "A1"}], "image": "bad"}):
            self.assertEqual(app.test_client().post("/", json=data).status_code, 400)
        runtime.assert_not_called()
