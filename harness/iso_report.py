"""邻核隔离仿真日志解析：把 tb_neighbor_isolate 的结构化输出转换为样本行与终评摘要。"""

from __future__ import annotations

from harness import log_parser

POLICY_SEAL = "seal"
POLICY_BLEED = "bleed"

POLICY_LABELS = {
    "0": "邻核密封",
    "1": "邻核被串清零",
}

CTX_LABELS = {
    "0": "双核皆净对照",
    "1": "高频忙碌期故障",
    "2": "低频空闲期故障",
    "3": "慢存回填半途故障",
}

DIR_LABELS = {
    "1": "甲核故障·乙核旁观",
    "0": "乙核故障·甲核旁观",
}


def normalize_policy(policy: str | None) -> str:
    value = (policy or POLICY_SEAL).strip().lower()
    return POLICY_BLEED if value in ("bleed", "1", "被串", "串清") else POLICY_SEAL


def policy_code(policy: str) -> str:
    return "1" if policy == POLICY_BLEED else "0"


def policy_label(policy: str) -> str:
    return "邻核被串清零" if policy == POLICY_BLEED else "邻核密封"


def parse_cases(log: str) -> list[dict[str, str]]:
    return log_parser.parse_tagged_lines(log, "ISO_CASE")


def parse_threads(log: str) -> dict[str, str]:
    rows = log_parser.parse_tagged_lines(log, "ISO_THREADS")
    return rows[-1] if rows else {}


def parse_summary(log: str) -> dict[str, str]:
    rows = log_parser.parse_tagged_lines(log, "ISO_SUMMARY")
    return rows[-1] if rows else {}


def case_view(case: dict[str, str]) -> dict[str, str]:
    """把一条原始样本整理成观测所需字段，判定去留与隔离是否达标。"""
    policy = "1" if case.get("policy") == "1" else "0"
    stamp_before = int(case.get("b_stamp_before", "0") or 0)
    stamp_after = int(case.get("b_stamp_after", "0") or 0)
    gold_before = int(case.get("b_gold_before", "0") or 0)
    gold_after = int(case.get("b_gold_after", "0") or 0)
    drop = int(case.get("b_drop", "0") or 0)
    ctx = case.get("ctx", "0")
    tag = case.get("tag", "")

    if ctx == "0":
        verdict = "两侧独立同亮绿灯"
        stamp_fate = "各自保留"
    elif policy == "0":
        verdict = "原样保留" if stamp_after == stamp_before else "意外丢失"
        stamp_fate = "保留"
    else:
        verdict = "清空为空集" if stamp_after == 0 else "残留未清"
        stamp_fate = "清零"

    return {
        "tag": tag,
        "policy": policy,
        "policy_label": POLICY_LABELS.get(policy, policy),
        "ctx": ctx,
        "ctx_label": CTX_LABELS.get(ctx, f"样本 {ctx}"),
        "dir": case.get("dir", "1"),
        "dir_label": DIR_LABELS.get(case.get("dir", "1"), "—"),
        "stamp_before": stamp_before,
        "stamp_after": stamp_after,
        "stamp_fate": stamp_fate,
        "stamp_verdict": verdict,
        "gold_before": gold_before,
        "gold_after": gold_after,
        "gold_verdict": "原样保留" if gold_after == gold_before else ("如实清空" if gold_after == 0 else "异常"),
        "drop": drop,
        "b_bleed": case.get("b_bleed", "0"),
        "a_bleed": case.get("a_bleed", "0"),
        "victim_seal": case.get("victim_seal", "0"),
        "victim_alarm": case.get("victim_alarm", "0"),
        "other_alarm": case.get("other_alarm", "0"),
        "b_digest": case.get("b_digest", "0"),
        "a_digest": case.get("a_digest", "0"),
        "expect": case.get("expect", ""),
        "result": case.get("result", ""),
        "is_restart": tag.startswith("restart"),
    }


def cases_for_policy(cases: list[dict[str, str]], policy: str) -> list[dict[str, str]]:
    code = policy_code(policy)
    return [case_view(c) for c in cases if c.get("policy", "0") == code]


def policy_holds(cases: list[dict[str, str]], policy: str) -> bool:
    """所选口径是否全程贯通：该口径下所有非对照样本都须达标且去留方向一致。"""
    code = policy_code(policy)
    relevant = [c for c in cases if c.get("policy", "0") == code]
    if not relevant:
        return False
    ok = True
    for raw in relevant:
        if raw.get("result") != "pass":
            ok = False
            continue
        if raw.get("ctx") == "0":
            continue
        if policy == POLICY_SEAL:
            if raw.get("expect") != "preserve":
                ok = False
        else:
            if raw.get("expect") != "clear":
                ok = False
    return ok
