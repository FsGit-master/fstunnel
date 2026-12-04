from pathlib import Path
import unittest
ROOT=Path(__file__).resolve().parents[1]
S=(ROOT/"install.sh").read_text()
class UI148Tests(unittest.TestCase):
 def test_tester_is_fully_removed(self):
  self.assertFalse((ROOT/"connection_tester.py").exists())
  self.assertNotIn("run_connection_tester",S)
  self.assertNotIn("connection_tester.py",S)
 def test_removed_menu_options_are_absent(self):
  menu=S[S.index("\nmenu(){"):S.index('if [[ "${1:-}" == --check ]]')]
  for x in ('[7]','[8]','      7)','      8)'):
   self.assertNotIn(x,menu)
  self.assertIn('[10]${N} Network optimization',menu)
  self.assertIn('      10) run_network_optimizer',menu)
 def test_main_ui_does_not_expose_engine_brands(self):
  for x in ('DaggerConnect','PenguTunnel','EZTunnel Tools','FsTunnel Connection Tester'):
   self.assertNotIn(x,S[S.index("\nmenu(){"):S.index('if [[ "${1:-}" == --check ]]')])
 def test_low_latency_is_default(self):
  self.assertGreaterEqual(S.count("${tune_profile:-gaming}"),2)
  self.assertIn("selected=$(ask 'select' '4')",S)
 def test_removed_runtime_is_not_required(self):
  self.assertNotIn('runtime.tar.gz',S)
if __name__=="__main__": unittest.main(verbosity=2)
