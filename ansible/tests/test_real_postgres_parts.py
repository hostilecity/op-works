"""real_postgres_move.py's tests are split over Infra CI's jobs: none may be in no job, and no job may be missing."""
import importlib.util
import unittest
from pathlib import Path
from unittest import mock

import yaml

SPEC = importlib.util.spec_from_file_location("real_postgres_move", Path(__file__).with_name("real_postgres_move.py"))
real = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(real)
WORKFLOW = Path(__file__).resolve().parents[2] / ".github/workflows/infra-ci-full.yml"
TESTS = unittest.TestLoader().getTestCaseNames(real.RealMoveTest)


class PartsTest(unittest.TestCase):
    def test_its_tests_are_all_in_one_class(self):
        classes = [name for name, found in vars(real).items() if isinstance(found, type) and issubclass(found, unittest.TestCase)]
        self.assertEqual(classes, ["RealMoveTest"])  # main runs no other

    def test_every_test_is_in_a_part_and_in_the_classs_order(self):
        self.assertEqual(sorted({name for part in real.PARTS.values() for name in part}), sorted(TESTS))
        for part, names in real.PARTS.items():
            self.assertEqual(names, [name for name in TESTS if name in names], part)

    def test_only_the_move_after_everything_is_in_more_than_one_and_it_is_in_each(self):
        often = {name: sum(name in part for part in real.PARTS.values()) for name in TESTS}
        self.assertEqual({name: count for name, count in often.items() if count != 1}, {"test_7_after_all_that_it_still_moves": len(real.PARTS)})

    def test_infra_ci_runs_each_part(self):
        job = yaml.safe_load(WORKFLOW.read_text())["jobs"]["postgres"]
        self.assertEqual(job["strategy"], {"fail-fast": False, "matrix": {"part": list(real.PARTS)}})
        self.assertEqual(job["steps"][-1]["env"], {"PART": "${{ matrix.part }}"})
        self.assertTrue(job["steps"][-1]["run"].endswith('real_postgres_move.py "$PART"'), job["steps"][-1]["run"])

    def test_it_runs_the_parts_tests_and_no_others_and_fails_when_one_does(self):
        ran = []
        stand_ins = {name: lambda _, name=name: ran.append(name) for name in TESTS}
        with mock.patch.multiple(real.RealMoveTest, setUpClass=lambda: None, **stand_ins), mock.patch("sys.stderr"):
            for part, names in real.PARTS.items():
                ran.clear()
                self.assertEqual((real.main(part), ran), (0, names))
            ran.clear()
            self.assertEqual((real.main(), ran), (0, TESTS))
            self.assertRaises(KeyError, real.main, "kills")
            with mock.patch.object(real.RealMoveTest, real.PARTS["size and waiting"][-1], lambda one: one.fail("no")):
                self.assertEqual(real.main("size and waiting"), 1)
            with mock.patch.object(real.RealMoveTest, real.PARTS["size and waiting"][-1], lambda one: one.skipTest("no")):
                self.assertEqual(real.main("size and waiting"), 1)
            with mock.patch.object(real.RealMoveTest, "setUpClass", mock.Mock(side_effect=unittest.SkipTest("no"))):
                self.assertEqual(real.main("size and waiting"), 1)
            with mock.patch.dict(real.PARTS, {"size and waiting": []}):
                self.assertEqual(real.main("size and waiting"), 1)


if __name__ == "__main__":
    unittest.main()
