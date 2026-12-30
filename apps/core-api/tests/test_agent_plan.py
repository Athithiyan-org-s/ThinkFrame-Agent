import unittest

from agent_plan import Plan


def node(name, *after):
    return {"id": name, "action": "text.count", "after": list(after)}


def plan(*nodes, limit=8):
    return Plan.from_proposal({"version": 1, "tasks": list(nodes)}, step_limit=limit)


class PlanTests(unittest.TestCase):
    def test_branch_and_join_out_of_order(self):
        graph = plan(node("join", "a", "b"), node("a", "start"), node("b", "start"), node("start"))

        def ready(completed=(), running=(), concurrency=2):
            return [t.task_id for t in graph.ready(
                completed=frozenset(completed), running=frozenset(running), concurrency=concurrency
            )]

        self.assertEqual(ready(), ["start"])
        self.assertEqual(ready(["start"]), ["a", "b"])
        self.assertEqual(ready(["start"], ["b"], 1), [])
        self.assertEqual(ready(["start"], ["b"]), ["a"])
        self.assertEqual(ready(["a", "start"], ["b"]), [])
        self.assertEqual(ready(["a", "start", "b"]), ["join"])
        self.assertEqual(ready(["a", "start", "b", "join"]), [])

    def test_rejects_invalid_graphs(self):
        for nodes in [
            [], [node("a"), node("a")], [node("a", "foreign"), node("b")],
            [node("a", "b"), node("b", "a")], [node("a", "a"), node("b")],
            [node("a", "b", "b"), node("b"), node("c")],
            [node("a") | {"granted": True}], [node("a") | {"action": "text;exec"}],
            [node("a") | {"after": "other"}], [node("A")], [node("a" * 81)],
        ]:
            with self.subTest(nodes=nodes), self.assertRaises(ValueError):
                plan(*nodes)

    def test_model_cannot_supply_version_or_policy_extensions(self):
        for proposal in [
            {"version": True, "tasks": [node("a")]}, {"version": 2, "tasks": [node("a")]},
            {"version": 1, "tasks": [node("a")], "allowed": True}, {"version": 1},
        ]:
            with self.subTest(proposal=proposal), self.assertRaises(ValueError):
                Plan.from_proposal(proposal, step_limit=1)

    def test_budget(self):
        for budget in [True, 1.0, 0, 26]:
            with self.subTest(budget=budget), self.assertRaises(ValueError):
                plan(node("a"), limit=budget)
        with self.assertRaises(ValueError):
            plan(node("a"), node("b"), limit=1)

    def test_invalid_snapshots(self):
        graph = plan(node("a"), node("b", "a"))
        for done, active in [({"z"}, set()), ({"a"}, {"a"}), (set(), {"b"}), ({"b"}, set())]:
            with self.subTest(done=done, active=active), self.assertRaises(ValueError):
                graph.ready(completed=frozenset(done), running=frozenset(active), concurrency=1)
        with self.assertRaises(ValueError):
            graph.ready(completed=frozenset(), running=frozenset(), concurrency=True)
