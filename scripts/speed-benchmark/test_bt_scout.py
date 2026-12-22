import base64
import hashlib
import json
import subprocess
import sys
import types
import unittest
from unittest.mock import patch

import bt_scout


class ScoutTests(unittest.TestCase):
    def test_public_and_loopback_are_disjoint_and_bounded(self):
        addresses = [('127.0.0.1', 1), ('10.0.0.1', 2), ('::1', 3),
                     ('::ffff:127.0.0.1', 1), ('example.org', 4), ('1.1.1.1', 0),
                     ('198.18.0.1', 5), ('ff02::1', 6), ('1.1.1.1', 7),
                     ('1.1.1.1', 7), ('2606:4700:4700::1111', 8)]
        self.assertEqual(bt_scout.allowed_peers(addresses, True), ['127.0.0.1:1'])
        self.assertEqual(bt_scout.allowed_peers(addresses, False),
                         ['1.1.1.1:7', '[2606:4700:4700::1111]:8'])
        self.assertEqual(len(bt_scout.allowed_peers(
            [('1.1.1.1', n) for n in range(1, 30)], False)), bt_scout.MAX_PEERS)

    def test_only_matching_public_v1_info_is_forwarded(self):
        raw = b'd4:name1:xe'
        ih = hashlib.sha1(raw).hexdigest()
        self.assertEqual(bt_scout.envelope(ih, raw, lambda _: {}),
                         b'd4:info' + raw + b'e')
        for info in ({b'private': 1}, {b'meta version': 2}, None):
            self.assertIsNone(bt_scout.envelope(ih, raw, lambda _: info))
        self.assertIsNone(bt_scout.envelope(ih, raw + b'x', lambda _: {}))

    def test_timeout_payload_or_bad_identity_always_falls_back(self):
        fake_lt = types.SimpleNamespace(bdecode=lambda _: {})
        raw = b'd4:name1:xe'
        ih = hashlib.sha1(raw).hexdigest()
        with patch.dict(sys.modules, libtorrent=fake_lt), patch('subprocess.run') as run:
            for blob, payload in [(raw, 1), (b'bad', 0)]:
                result = dict(reason='ready', info=base64.b64encode(blob).decode(),
                              payload=payload, addresses=[['1.1.1.1', 1]])
                run.return_value = subprocess.CompletedProcess([], 0, json.dumps(result))
                self.assertEqual(bt_scout.scout(ih, {}, [], loopback=False),
                                 ('invalid', None, []))
            run.side_effect = subprocess.TimeoutExpired([], 4)
            self.assertEqual(bt_scout.scout(ih, {}, [], loopback=False, budget=4),
                             ('worker-timeout', None, []))

    def test_lookup_never_opens_a_payload_handle(self):
        class Reply:
            info_hash = bytes(20)

            def peers(self):
                return [('1.1.1.1', 7)]

        session = types.SimpleNamespace(dht_get_peers=self.assertIsNotNone,
                                        pop_alerts=lambda: [Reply()])
        flags = types.SimpleNamespace(dht_notification=1, dht_operation_notification=2)
        fake = types.SimpleNamespace(alert=types.SimpleNamespace(category_t=flags),
                                     session=lambda cfg: session, sha1_hash=bytes,
                                     dht_get_peers_reply_alert=Reply)
        with patch.dict(sys.modules, libtorrent=fake), patch('time.sleep'):
            self.assertEqual(bt_scout.lookup('00' * 20, {'enable_dht': True}, 1)['reason'],
                             'peers')
            self.assertEqual(bt_scout.lookup('00' * 20, {}, 1)['reason'], 'unsupported')
