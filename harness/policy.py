"""邻核隔离口径的持久化选择：口径写入 policies/ 目录，冷启动后仍锚定同一套规则。"""

from __future__ import annotations

from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
POLICIES_DIR = ROOT / "policies"
ACTIVE_FILE = POLICIES_DIR / "active_policy.cfg"

POLICIES = {
    "seal": {
        "code": "dual_seal",
        "name": "邻核密封",
        "desc": "邻核故障期间本核命中戳记与黄金主存对读痕迹维持故障前原状",
    },
    "bleed": {
        "code": "dual_bleed",
        "name": "邻核被串清零",
        "desc": "邻核故障沿同步清空本核命中戳记为空集，黄金主存对读如实反映被串结果",
    },
}


def read_active() -> str:
    """读取当前生效口径；缺省回落邻核密封，保证干净运行行为不变。"""
    try:
        for line in ACTIVE_FILE.read_text(encoding="utf-8").splitlines():
            if "=" in line:
                k, v = line.split("=", 1)
                if k.strip() == "policy":
                    value = v.strip().lower()
                    if value in POLICIES:
                        return value
    except FileNotFoundError:
        pass
    return "seal"


def write_active(policy: str) -> str:
    policy = policy.strip().lower()
    if policy not in POLICIES:
        raise ValueError(f"未知隔离口径: {policy}")
    POLICIES_DIR.mkdir(parents=True, exist_ok=True)
    info = POLICIES[policy]
    ACTIVE_FILE.write_text(
        f"policy={policy}\ncode={info['code']}\nname={info['name']}\ndesc={info['desc']}\n",
        encoding="utf-8",
    )
    return policy
