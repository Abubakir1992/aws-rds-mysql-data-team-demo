import io
import os
import unittest
from types import SimpleNamespace
from unittest.mock import Mock, patch

from app import main


class UIImageTest(unittest.TestCase):
    def test_signed_s3_fetch_and_same_origin_html(self):
        get_object = Mock(return_value={"Body": io.BytesIO(b"<svg/>")})
        factory = Mock(return_value=SimpleNamespace(get_object=get_object))
        with patch.dict(os.environ, {"IMAGE_BUCKET": "private-bucket", "IMAGE_REGION": "us-west-2"}):
            with patch.dict("sys.modules", {"boto3": SimpleNamespace(client=factory),
                                            "botocore.config": SimpleNamespace(Config=Mock())}):
                result = main.web({"rawPath": "/images/database.svg"}, None)
        self.assertEqual(result["statusCode"], 200)
        self.assertEqual(result["body"], "<svg/>")
        self.assertEqual(result["headers"]["Content-Type"], "image/svg+xml")
        self.assertEqual(factory.call_args.kwargs["region_name"], "us-west-2")
        self.assertTrue(factory.call_args.kwargs["use_ssl"])
        get_object.assert_called_once_with(Bucket="private-bucket", Key="ui/database.svg")
        home = main.web({"rawPath": "/"}, None)
        self.assertIn("img-src 'self'", home["headers"]["Content-Security-Policy"])
        self.assertIn('src="/images/database.svg"', home["body"])
        self.assertIn('src="/images/chart-column.svg"', main.web({"rawPath": "/data"}, None)["body"])

    def test_no_arbitrary_object_lookup(self):
        with patch.object(main, "image_response") as fetch:
            for path in ("/images/secret", "/images/../database.svg", "/images/database.svg/"):
                self.assertEqual(main.web({"rawPath": path}, None)["statusCode"], 404)
            fetch.assert_not_called()

    def test_checked_in_images_are_only_static_geometry(self):
        from pathlib import Path
        from xml.etree import ElementTree
        root = Path(__file__).resolve().parents[1] / "assets"
        attributes = {"width", "height", "viewBox", "fill", "stroke",
                      "stroke-width", "stroke-linecap", "stroke-linejoin",
                      "d", "cx", "cy", "rx", "ry", "x1", "x2", "y1", "y2"}
        prefix = "{http://www.w3.org/2000/svg}"
        for name in ("database.svg", "chart-column.svg"):
            content = (root / name).read_bytes()
            self.assertLess(len(content), 16384)
            self.assertNotIn(b"<!", content)
            for node in ElementTree.fromstring(content).iter():
                self.assertIn(node.tag, {prefix + tag for tag in ("svg", "path", "ellipse", "line")})
                self.assertLessEqual(set(node.attrib), attributes)
                self.assertTrue(all("url(" not in value.lower() for value in node.attrib.values()))
