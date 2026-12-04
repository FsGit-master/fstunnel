from pathlib import Path
import unittest
ROOT=Path(__file__).resolve().parents[1]
class RemovedTesterTests(unittest.TestCase):
 def test_connection_tester_module_and_menu_are_absent(self):
  self.assertFalse((ROOT/"connection_tester.py").exists())
  s=(ROOT/"install.sh").read_text()
  self.assertNotIn("run_connection_tester",s)
  self.assertNotIn("connection_tester.py",s)
if __name__=="__main__": unittest.main(verbosity=2)
