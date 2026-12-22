import os
import unittest
from unittest.mock import Mock, patch

import email_server as server


class ConfirmationTest(unittest.TestCase):
    @patch.dict(os.environ, {"SES_FROM_ADDRESS": "shop@example.com"})
    @patch("email_server.boto3.client")
    def test_ses_confirmation(self, client):
        request = server.demo_pb2.SendOrderConfirmationRequest(email="buyer@example.com")
        request.order.order_id = "order-123"
        server.EmailService().SendOrderConfirmation(request, Mock())
        client.assert_called_once_with("sesv2")
        payload = client.return_value.send_email.call_args.kwargs
        self.assertEqual(payload["Destination"]["ToAddresses"], [request.email])
        self.assertIn(request.order.order_id, payload["Content"]["Simple"]["Body"]["Html"]["Data"])
