"""Isolated checks for the gateway delivery switch. Never contact a provider."""
import tempfile
import unittest
from types import SimpleNamespace

from bridge.features.notifications.channels import Notifications, channels, save_settings, settings


class AssistantDeliveryTest(unittest.TestCase):
    def test_delivery_gate_preserves_channels_and_mobile(self):
        with tempfile.TemporaryDirectory() as directory:
            self.assertTrue(settings(directory)['thirdPartyEnabled'])
            save_settings(directory, {'enabled': True, 'topic': 'example', 'token': 'fixture'})
            before = settings(directory)
            self.assertIn('ntfy', channels(before))
            save_settings(directory, {'thirdPartyEnabled': False})
            muted = settings(directory)
            self.assertEqual(muted, {**before, 'thirdPartyEnabled': False})
            manager = SimpleNamespace(mobile=SimpleNamespace(value={'streamId': 'test'}))
            self.assertEqual(Notifications._targets(manager, muted), {'mobile': 'mobile:test'})
            with self.assertRaises(ValueError):
                save_settings(directory, {'thirdPartyEnabled': 'false'})
            save_settings(directory, {'thirdPartyEnabled': True})
            self.assertEqual(settings(directory), before)
