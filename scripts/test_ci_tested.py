import copy
import pathlib
import sys
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import ci_tested

REPO = "owner/repo"
COMMIT, HEAD, TREE, OTHER = "a" * 40, "b" * 40, "c" * 40, "d" * 40
ENV = {
    "GITHUB_EVENT_NAME": "push",
    "GITHUB_REF": "refs/heads/main",
    "GITHUB_RUN_ATTEMPT": "1",
    "GITHUB_REPOSITORY": REPO,
    "GITHUB_SHA": COMMIT,
}
PULL = {
    "merged_at": "2026-01-01T00:00:00Z",
    "merge_commit_sha": COMMIT,
    "base": {"ref": "main", "repo": {"full_name": REPO}},
    "head": {"sha": HEAD},
}
RUN = {
    "id": 7,
    "event": "pull_request",
    "path": ".github/workflows/ci.yml",
    "head_sha": HEAD,
    "status": "completed",
    "conclusion": "success",
    "run_started_at": "2026-01-01T10:00:00Z",
}
JOBS = [
    {"name": "main-and-app", "conclusion": "success"},
    {"name": "quick-and-serial", "conclusion": "success"},
    {"name": "build-lint-test", "conclusion": "success"},
    {"name": "package", "conclusion": "success"},
]
ARTIFACT = {"name": f"tested-{TREE}", "expired": False, "workflow_run": {"id": 7}}


class Tested(unittest.TestCase):
    def setUp(self):
        self.pulls = [copy.deepcopy(PULL)]
        self.runs = [copy.deepcopy(RUN)]
        self.jobs = copy.deepcopy(JOBS)
        self.artifacts = [copy.deepcopy(ARTIFACT)]

    def get(self, path):
        if path.endswith("/pulls"):
            return self.pulls
        if "/jobs" in path:
            return {"jobs": self.jobs}
        if "/artifacts" in path:
            return {"artifacts": self.artifacts}
        return {"total_count": len(self.runs), "workflow_runs": self.runs}

    def run_id(self, tree=TREE, get=None, **env):
        return ci_tested.decide({**ENV, **env}, tree, get or self.get)[0]

    def test_identical_files_skip(self):
        self.assertEqual(self.run_id(), 7)

    def test_only_a_first_push_to_main_can_skip(self):
        self.assertIsNone(self.run_id(GITHUB_EVENT_NAME="pull_request"))
        self.assertIsNone(self.run_id(GITHUB_REF="refs/heads/other"))
        self.assertIsNone(self.run_id(GITHUB_RUN_ATTEMPT="2"))

    def test_different_files_run(self):
        self.assertIsNone(self.run_id(tree=OTHER))
        self.assertIsNone(self.run_id(tree=""))

    def test_the_pull_request_must_be_the_one_that_merged(self):
        for change in (
            {"merged_at": None},
            {"merge_commit_sha": OTHER},
            {"base": {"ref": "other", "repo": {"full_name": REPO}}},
            {"base": {"ref": "main", "repo": {"full_name": "fork/repo"}}},
        ):
            self.pulls = [{**PULL, **change}]
            self.assertIsNone(self.run_id(), change)

    def test_the_run_must_be_a_passing_check_of_that_head(self):
        for change in (
            {"event": "push"},
            {"path": ".github/workflows/other.yml"},
            {"head_sha": OTHER},
            {"status": "in_progress"},
            {"conclusion": "failure"},
            {"conclusion": "cancelled"},
            {"conclusion": None},
        ):
            self.runs = [{**RUN, **change}]
            self.assertIsNone(self.run_id(), change)

    def test_the_record_must_belong_to_that_run(self):
        self.artifacts = [{**ARTIFACT, "workflow_run": {"id": 8}}]
        self.assertIsNone(self.run_id())

    def test_every_part_must_have_passed(self):
        for part in range(4):
            for conclusion in ("failure", "cancelled", "skipped", "timed_out", None):
                self.jobs = copy.deepcopy(JOBS)
                self.jobs[part]["conclusion"] = conclusion
                self.assertIsNone(self.run_id(), self.jobs[part])

    def test_a_missing_app_result_runs_everything(self):
        self.jobs = [job for job in JOBS if job["name"] != "package"]
        self.assertIsNone(self.run_id())

    def test_a_check_from_before_the_app_was_built_there_runs_everything(self):
        self.jobs = [
            {**job, "conclusion": "skipped"} if job["name"] == "package" else job for job in JOBS
        ]
        self.assertIsNone(self.run_id())

    def test_an_expired_record_runs_everything(self):
        self.artifacts = [{**ARTIFACT, "expired": True}]
        self.assertIsNone(self.run_id())

    def test_an_unknown_job_runs_everything(self):
        for conclusion in ("success", "failure", "skipped"):
            self.jobs = [*copy.deepcopy(JOBS), {"name": "other", "conclusion": conclusion}]
            self.assertIsNone(self.run_id(), conclusion)
        self.jobs = [*copy.deepcopy(JOBS), {"name": "package", "conclusion": "failure"}]
        self.assertIsNone(self.run_id())

    def history(self, records):
        def get(path):
            if path.endswith("/pulls"):
                return self.pulls
            if "/runs?" in path:
                return {"total_count": len(records), "workflow_runs": [run for run, _ in records]}
            run_id = int(path.split("/runs/")[1].split("/")[0])
            if "/jobs" in path:
                return {"jobs": JOBS}
            return {
                "artifacts": [
                    {"name": f"tested-{tree}", "expired": False, "workflow_run": {"id": run_id}}
                    for run, tree in records
                    if run["id"] == run_id
                ]
            }

        return get

    def test_a_fork_with_its_own_workflow_cannot_vouch_for_another_pull_request(self):
        forged = {**RUN, "id": 9, "head_sha": OTHER}
        self.assertIsNone(self.run_id(get=self.history([(forged, TREE)])))

    def test_an_older_pass_of_the_same_pull_request_on_another_base_does_not_count(self):
        self.assertIsNone(self.run_id(get=self.history([(RUN, OTHER)])))
        newer = {**RUN, "id": 8}
        self.assertEqual(self.run_id(get=self.history([(RUN, OTHER), (newer, TREE)])), 8)

    def test_a_newer_run_that_did_not_pass_outweighs_an_older_pass(self):
        outcomes = [("completed", "failure"), ("completed", "cancelled"), ("in_progress", None), ("queued", None)]
        for status, conclusion in outcomes:
            for run_id in (6, 8):
                other = {**RUN, "id": run_id, "status": status, "conclusion": conclusion}
                newer = {**other, "run_started_at": "2026-01-01T11:00:00Z"}
                older = {**other, "run_started_at": "2026-01-01T09:00:00Z"}
                for tree in (TREE, OTHER):
                    for records in ([(newer, tree), (RUN, TREE)], [(RUN, TREE), (newer, tree)]):
                        self.assertIsNone(self.run_id(get=self.history(records)), (newer, tree))
                self.assertIsNone(self.run_id(get=self.history([(other, TREE), (RUN, TREE)])))
                self.assertEqual(self.run_id(get=self.history([(RUN, TREE), (older, TREE)])), 7)

    def test_an_incomplete_list_of_runs_runs_everything(self):
        answer = {"total_count": 2, "workflow_runs": [RUN]}
        self.assertIsNone(self.run_id(get=lambda path: answer if "/runs?" in path else self.get(path)))

    def test_two_pull_requests_with_the_same_head_count_only_for_the_files_tested(self):
        other = {**PULL, "merge_commit_sha": OTHER, "merged_at": None}
        self.pulls = [other, PULL]
        twin = {**RUN, "id": 8}
        self.assertIsNone(self.run_id(get=self.history([(twin, OTHER)])))
        self.assertEqual(self.run_id(get=self.history([(twin, OTHER), (RUN, TREE)])), 7)
        self.pulls = [other]
        self.assertIsNone(self.run_id(get=self.history([(RUN, TREE)])))

    def test_missing_records_run(self):
        for name in ("pulls", "runs", "jobs", "artifacts"):
            self.setUp()
            setattr(self, name, [])
            self.assertIsNone(self.run_id(), name)

    def test_errors_and_unreadable_answers_run(self):
        def broken(path):
            raise OSError("offline")

        self.assertIsNone(self.run_id(get=broken))
        self.assertIsNone(self.run_id(get=lambda path: {"message": "rate limited"}))


if __name__ == "__main__":
    unittest.main()
