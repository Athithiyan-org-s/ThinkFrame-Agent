import pytest

from agent_runtime import AgentStep, synthetic_plan


@pytest.mark.parametrize("limit,count",[(1,1),(2,2),(3,3),(25,3)])
def test_synthetic_plan_is_bounded_and_dependency_ordered(limit,count):
    plan=synthetic_plan(limit)
    completed=frozenset()
    while len(completed)<count:
        ready=plan.ready(completed=completed,running=frozenset(),concurrency=1)
        assert len(ready)==1
        completed=completed|{ready[0].task_id}
    assert len(plan.tasks)==count


def test_step_rejects_mismatched_usage_and_action():
    with pytest.raises(ValueError):
        AgentStep(sequence=1,action="review",text="x",input_units=1,output_units=1)
    with pytest.raises(ValueError):
        AgentStep(sequence=1,action="draft",text="x",input_units=1,output_units=2)
