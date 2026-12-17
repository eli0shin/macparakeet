"""Test re-running the jobs GitHub never started.

Tests that inspect implementation files for literal text are absolutely unacceptable.
"""

import copy
import json
from pathlib import Path
import subprocess
import unittest

import rerun_unacquired as rerun

FIXTURES = Path(__file__).resolve().parent / "fixtures" / "rerun-unacquired"
SWIFT = "Swift 6 Build, Tests, and CLI Smoke"
DMG = "Build Signed and Notarized Test DMG"


def fixture(name):
    return json.loads((FIXTURES / f"{name}.json").read_text())


class Fixtures(unittest.TestCase):
    def test_each_fixture(self):
        names = sorted(FIXTURES.glob("*.json"))
        self.assertGreater(len(names), 0)
        for path in names:
            with self.subTest(path.stem):
                f = json.loads(path.read_text())
                p = rerun.plan(f["run"], f["jobs"]["jobs"], f["annotations"], f["newest_run_id"])
                self.assertEqual(p.action, f["expect"]["action"], p.reason)
                self.assertEqual([job["name"] for job in p.jobs], f["expect"]["jobs"])
                self.assertIn(f["expect"]["reason"], p.reason)


def no_jobs_asked(run_id):
    raise AssertionError(f"asked for run {run_id}'s jobs")


class NewestRun(unittest.TestCase):
    def setUp(self):
        self.run = {"id": 50, "head_branch": "main", "event": "workflow_run", "workflow_id": 7}

    def newest(self, runs, has_jobs=no_jobs_asked):
        return rerun.newest(runs, self.run, has_jobs)

    def test_skipped_release_runs_are_not_newer(self):
        runs = [{"id": 53, "conclusion": "skipped"}, {"id": 52, "conclusion": "skipped"},
                {"id": 50, "conclusion": "failure"}]
        self.assertEqual(self.newest(runs), 50)

    def test_a_newer_release_that_ran_or_is_running_is_newer(self):
        for conclusion in ("success", "failure", None):
            with self.subTest(conclusion):
                runs = [{"id": 53, "conclusion": "skipped"}, {"id": 52, "conclusion": conclusion},
                        {"id": 50, "conclusion": "failure"}]
                self.assertEqual(self.newest(runs), 52)

    def test_a_release_cancelled_while_it_waited_is_not_newer(self):
        # Real: release run 34539992402 waited behind 34539949530 in the release's concurrency
        # group and was cancelled, with no jobs, when 34540829020 arrived.
        run = {**self.run, "id": 34539949530}
        runs = [{"id": 34540829020, "conclusion": "skipped"},
                {"id": 34539992402, "conclusion": "cancelled"},
                {"id": 34539949530, "conclusion": "failure"}]
        asked = []
        newest_id = rerun.newest(runs, run, lambda run_id: asked.append(run_id) or False)
        self.assertEqual((newest_id, asked), (34539949530, [34539992402]))

    def test_a_newer_run_cancelled_after_its_jobs_existed_is_newer(self):
        runs = [{"id": 52, "conclusion": "cancelled"}, {"id": 50, "conclusion": "failure"}]
        self.assertEqual(self.newest(runs, has_jobs=lambda run_id: True), 52)

    def test_runs_older_than_the_run_are_not_looked_at(self):
        runs = [{"id": 51, "conclusion": "skipped"}, {"id": 50, "conclusion": "failure"},
                {"id": 49, "conclusion": "cancelled"}]
        self.assertEqual(self.newest(runs), 50)

    def test_only_skipped_runs_leave_the_run_newest(self):
        runs = [{"id": 51 + i, "conclusion": "skipped"} for i in range(100)]
        self.assertEqual(self.newest(runs), 50)

    def test_github_asks_for_the_runs_of_the_workflow_on_the_branch_for_the_event(self):
        paths = []

        class Recording(rerun.GitHub):
            def call(self, method, path):
                paths.append((method, path))
                if path.startswith("actions/runs/"):
                    return {"total_count": 0, "jobs": []}
                return {"workflow_runs": [{"id": 52, "conclusion": "cancelled"},
                                          {"id": 51, "conclusion": "skipped"},
                                          {"id": 50, "conclusion": "failure"}]}

        newest_id = Recording("owner/repo").newest_run_id({**self.run, "head_branch": "a/b"})
        self.assertEqual(newest_id, 50)
        self.assertEqual(paths, [
            ("GET", "actions/workflows/7/runs?branch=a%2Fb&event=workflow_run&per_page=100"),
            ("GET", "actions/runs/52/jobs?per_page=1"),
        ])


class FakeGitHub:

    def __init__(self, attempts, newest_run_id=None, refuse_after=None):
        self.attempts = attempts
        self.attempt = 1
        self.running = False
        self.newest = newest_run_id
        self.refuse_after = refuse_after
        self.calls = []

    def _fixture(self):
        return self.attempts[min(self.attempt, len(self.attempts)) - 1]

    def run(self, run_id):
        if self.running:
            self.running = False
            return {**self._fixture()["run"], "run_attempt": self.attempt, "status": "in_progress"}
        return {**self._fixture()["run"], "run_attempt": self.attempt, "status": "completed"}

    def jobs(self, run_id, attempt):
        assert attempt == self.attempt
        return self._fixture()["jobs"]["jobs"]

    def annotations(self, job_id):
        self.calls.append(("annotations", job_id))
        return self._fixture()["annotations"].get(str(job_id), [])

    def newest_run_id(self, run):
        return self.newest or run["id"]

    def _rerun(self):
        self.attempt += 1
        self.running = True

    def rerun_failed(self, run_id):
        self.calls.append(("rerun_failed", run_id))
        self._rerun()

    def rerun_job(self, job_id):
        if (
            self.refuse_after is not None
            and len([c for c in self.calls if c[0] == "rerun_job"]) >= self.refuse_after
        ):
            raise subprocess.CalledProcessError(1, "gh", stderr="This workflow is already running")
        self.calls.append(("rerun_job", job_id))
        if not self.running:
            self._rerun()


def succeeded(f):
    f = copy.deepcopy(f)
    for job in f["jobs"]["jobs"]:
        if job["conclusion"] != "skipped":
            job.update(
                conclusion="success",
                runner_id=1,
                runner_name="GitHub Actions 1",
                steps=[{"name": "x"}],
            )
    f["annotations"] = {}
    return f


class Handle(unittest.TestCase):
    def go(self, gh, attempt=1, ticks=None):
        out, sleeps = [], []
        clock = iter(ticks) if ticks else None
        status = rerun.handle(
            gh,
            gh.attempts[0]["run"]["id"],
            attempt,
            sleep=sleeps.append,
            clock=(lambda: next(clock)) if clock else (lambda: 0),
            out=out.append,
        )
        return status, "\n".join(out), sleeps

    def reruns(self, gh):
        return [c for c in gh.calls if c[0] != "annotations"]

    def test_reruns_twice_then_leaves_it(self):
        f = fixture("main-ci-swift-unacquired")
        gh = FakeGitHub([f, f, f])
        status, out, sleeps = self.go(gh)
        self.assertEqual(status, 0)
        self.assertEqual(self.reruns(gh), [("rerun_failed", f["run"]["id"])] * 2)
        self.assertEqual(gh.attempt, 3)
        self.assertIn("Started attempt 2", out)
        self.assertIn("Started attempt 3", out)
        self.assertEqual(len(sleeps), 2)

    def test_stops_once_a_rerun_gets_its_runner(self):
        f = fixture("pr-ci-swift-unacquired")
        gh = FakeGitHub([f, succeeded(f)])
        status, out, _ = self.go(gh)
        self.assertEqual(status, 0)
        self.assertEqual(self.reruns(gh), [("rerun_failed", f["run"]["id"])])
        self.assertIn("Nothing re-run: no job was cancelled for never getting a runner", out)

    def test_reruns_the_release_job(self):
        f = fixture("release-unacquired")
        gh = FakeGitHub([f, succeeded(f)])
        status, out, _ = self.go(gh)
        self.assertEqual(status, 0)
        self.assertEqual(self.reruns(gh), [("rerun_failed", f["run"]["id"])])
        self.assertIn("`Build, Sign, and Publish GitHub Release` never got a runner", out)
        self.assertIn("Started attempt 2", out)

    def test_third_attempt_is_left(self):
        f = fixture("pr-ci-swift-unacquired-after-two-reruns")
        gh = FakeGitHub([f, f, f])
        gh.attempt = 3
        status, out, _ = self.go(gh, attempt=3)
        self.assertEqual((status, self.reruns(gh)), (0, []))
        self.assertIn("re-run 2 times already", out)

    def test_a_newer_attempt_is_left_to_its_own_event(self):
        f = fixture("main-ci-swift-unacquired")
        gh = FakeGitHub([f, f])
        gh.attempt = 2
        status, out, _ = self.go(gh, attempt=1)
        self.assertEqual((status, gh.calls), (0, []))
        self.assertIn("isn't its latest", out)

    def test_nothing_to_do_reads_no_annotations_of_jobs_that_ran(self):
        f = fixture("pr-ci-swift-failed")
        gh = FakeGitHub([f])
        status, out, _ = self.go(gh)
        self.assertEqual((status, gh.calls), (0, []))
        self.assertIn("Nothing re-run", out)

    def test_only_the_unacquired_job_beside_a_failure(self):
        f = fixture("ci-unacquired-and-a-real-failure")
        gh = FakeGitHub([f, f, f])
        swift = next(j["id"] for j in f["jobs"]["jobs"] if j["name"] == SWIFT)
        status, out, _ = self.go(gh)
        self.assertEqual(status, 0)
        self.assertEqual(self.reruns(gh), [("rerun_job", swift)] * 2)
        self.assertIn("`Preflight Checks and Change Classification` (failure) stays as it was", out)

    def test_a_refused_second_job_fails_after_the_summary(self):
        f = copy.deepcopy(fixture("ci-unacquired-and-a-real-failure"))
        swift = next(j for j in f["jobs"]["jobs"] if j["name"] == SWIFT)
        dmg = next(j for j in f["jobs"]["jobs"] if j["name"] == DMG)
        dmg.update({k: swift[k] for k in ("conclusion", "runner_id", "runner_name", "steps")})
        f["annotations"][str(dmg["id"])] = f["annotations"][str(swift["id"])]
        gh = FakeGitHub([f], refuse_after=1)
        status, out, _ = self.go(gh)
        self.assertEqual(status, 1)
        self.assertEqual(self.reruns(gh), [("rerun_job", swift["id"])])
        self.assertIn(f"`{DMG}` wasn't re-run: This workflow is already running", out)

    def test_a_newer_run_is_left_alone(self):
        f = fixture("main-ci-swift-unacquired")
        gh = FakeGitHub([f], newest_run_id=f["run"]["id"] + 1)
        status, out, _ = self.go(gh)
        self.assertEqual((status, self.reruns(gh)), (0, []))
        self.assertIn("a newer CI run on main started since", out)

    def test_gives_up_waiting(self):
        f = fixture("main-ci-swift-unacquired")
        gh = FakeGitHub([f, f])
        gh.run = lambda run_id: {
            **f["run"],
            "run_attempt": gh.attempt,
            "status": "in_progress" if gh.attempt == 2 else "completed",
        }
        status, out, sleeps = self.go(gh, ticks=[0, rerun.WAIT_SECONDS + 1])
        self.assertEqual(status, 0)
        self.assertEqual(len(sleeps), 1)
        self.assertIn("Stopped waiting for attempt 2", out)


if __name__ == "__main__":
    unittest.main()
