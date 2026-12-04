#!/usr/bin/env python3
"""Regression tests for FsTunnel 1.1.45 performance defaults."""
from pathlib import Path
import unittest
ROOT=Path(__file__).resolve().parents[1]

class PerformanceWizardTests(unittest.TestCase):
    def test_bulk_packet_transports_default_to_streaming_preset(self):
        s=(ROOT/'install.sh').read_text()
        self.assertIn("default_preset=3",s)
        self.assertIn('"$EZT_BIN" preset "$conf" "$resource_preset" --write',s)
    def test_network_optimizer_is_previewed_and_requires_confirmation(self):
        s=(ROOT/'install.sh').read_text()
        block=s.split('run_network_optimizer(){',1)[1].split('\n}\n\nmenu(){',1)[0]
        self.assertIn("ask_yn 'Apply the reversible network optimization now?'",block)
        self.assertIn('netopt_apply',block)
        self.assertIn('netopt_undo',block)
        self.assertNotIn('ensure_eztunnel',block)
        self.assertIn('10) run_network_optimizer',s)

if __name__=='__main__': unittest.main(verbosity=2)
