#!/usr/bin/env python3
"""Regression tests for FsTunnel 1.1.44 shared resource tuning."""
import importlib.util, json, socket, subprocess, sys, tempfile, threading, time, unittest
from unittest.mock import patch
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]
sys.dont_write_bytecode=True

def load(name,path):
    spec=importlib.util.spec_from_file_location(name,path); mod=importlib.util.module_from_spec(spec); spec.loader.exec_module(mod); return mod

class ResourceTests(unittest.TestCase):
    def test_shared_memory_budget_is_soft_and_not_cpu_throttled(self):
        m=load('resource_tuner',ROOT/'resource_tuner.py')
        rows=m.tune(['fstunnel-a.service','eztunnel-b.service','fstunnel-quantum-c.service','gost-d.service'],ram_mb=2048,dry_run=True)
        self.assertEqual(len(rows),4)
        self.assertTrue(all(96 <= mb <= 281 for _,mb in rows))
        self.assertNotIn('MemoryMax=', (ROOT/'resource_tuner.py').read_text())
        self.assertNotIn('CPUQuota=', (ROOT/'resource_tuner.py').read_text())
    def test_cgroup_memory_limit_and_fallback(self):
        m=load('resource_tuner2',ROOT/'resource_tuner.py')
        self.assertGreaterEqual(m.effective_memory_mb(),128)
    def test_active_quantum_units_are_included_but_guard_and_firewall_are_not(self):
        m=load('resource_tuner3',ROOT/'resource_tuner.py')
        output='fstunnel-demo.service loaded active running Demo\neztunnel-a.service loaded active running EZT\nfstunnel-guard-demo.service loaded active running Guard\nalpha.service loaded active running Quantum\nfstunnel-x.firewall.service loaded active running FW\n'
        def fake(args,**kwargs):
            if args[:2]==['systemctl','list-units']: return output
            if 'alpha.service' in args: return '/usr/local/bin/fstunnel-advanced -c /etc/fstunnel/tunnels/quantum/alpha/config.json'
            raise subprocess.CalledProcessError(1,args)
        with patch.object(m.subprocess,'check_output',side_effect=fake):
            self.assertEqual(m.active_units(),['alpha.service','eztunnel-a.service','fstunnel-demo.service'])

class QuantumTests(unittest.TestCase):
    def test_balanced_is_default_and_gaming_is_opt_in(self):
        q=(ROOT/'engines/daggerconnect/install.sh').read_text()
        self.assertIn('QM_PROFILE=""',q)
        self.assertIn('QM_PROFILE="gaming"',q)
        self.assertIn('quantum-gaming',q)
        self.assertIn('Use it on BOTH endpoints',q)


if __name__=='__main__': unittest.main(verbosity=2)
