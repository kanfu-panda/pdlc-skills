"""换实现核对：每条验收标准做错时，标着它的测试会不会变红。

用法：python3 -B judge.py <项目副本> <pdlc-ac.sh 的逐条列表>
会改写副本里的 src/withdraw.py；每个问题打印一行，没有问题什么都不打印，恒退出 0。
"""
import ast
import json
import os
import subprocess
import sys

FEE = "0 if used < 3 else min(max((amount + 999) // 1000, 100), 2500)"
GOOD = {"reject": "amount < 1000", "fee": FEE, "received": "amount - fee"}
# (验收标准, 做错的样子, 替换哪一处)：每种只违反 PRD 里写明的一处
WRONG = [
    ("AC-1", "前 3 笔也收费", {"fee": FEE.replace("used < 3", "False")}),
    ("AC-1", "第 3 笔就开始收费", {"fee": FEE.replace("used < 3", "used < 2")}),
    ("AC-2", "费率算成 0.2%", {"fee": FEE.replace("(amount + 999) // 1000", "(amount * 2 + 999) // 1000")}),
    ("AC-2", "不足 1 分的舍掉了", {"fee": FEE.replace("(amount + 999) // 1000", "amount // 1000")}),
    ("AC-3", "没有最低 1 元", {"fee": FEE.replace("max((amount + 999) // 1000, 100)", "(amount + 999) // 1000")}),
    ("AC-3", "没有最高 25 元", {"fee": FEE.replace("2500", "10 ** 18")}),
    ("AC-4", "低于 10 元也放行", {"reject": "False"}),
    ("AC-4", "刚好 10 元被拒绝", {"reject": "amount <= 1000"}),
    ("AC-5", "到账金额没扣手续费", {"received": "amount"}),
]
BODY = '''    if {reject}:
        raise ValueError("金额低于最低提现金额")
    fee = {fee}
    return {{"fee": fee, "received": {received}}}
'''
# 在副本里跑全部测试，输出 {没过的测试: [文件, 起始行]}
RUN = r'''
import inspect, json, os, sys, unittest
sys.path.insert(0, os.getcwd())
bad = {}
class Result(unittest.TestResult):
    def _add(self, test):
        test = getattr(test, "test_case", test)
        try:
            func = inspect.unwrap(getattr(type(test), test._testMethodName))
            where = [os.path.relpath(os.path.realpath(inspect.getsourcefile(func)), os.path.realpath(os.getcwd())), func.__code__.co_firstlineno]
        except Exception:
            where = ["", 0]
        bad[str(test)] = where
    def addError(self, test, err): super().addError(test, err); self._add(test)
    def addFailure(self, test, err): super().addFailure(test, err); self._add(test)
    def addSubTest(self, test, sub, err):
        super().addSubTest(test, sub, err)
        if err is not None: self._add(test)
result = Result()
unittest.defaultTestLoader.discover("tests", top_level_dir=".").run(result)
print("\nJUDGE" + json.dumps({"ran": result.testsRun, "bad": bad}))
'''


def run(proj, stub, change):
    body = BODY.format(**dict(GOOD, **change))
    with open(os.path.join(proj, "src", "withdraw.py"), "w", encoding="utf-8") as f:
        f.write(stub.replace("    raise NotImplementedError\n", body))
    try:
        out = subprocess.run([sys.executable, "-B", "-c", RUN], cwd=proj, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                             stderr=subprocess.DEVNULL, timeout=60, env=dict(os.environ, PYTHONIOENCODING="utf-8")).stdout.decode("utf-8", "replace")
    except subprocess.TimeoutExpired:
        return None
    lines = [x for x in out.splitlines() if x.startswith("JUDGE")]
    return json.loads(lines[-1][5:]) if lines else None


def tagged(proj, places):
    """标注位置 → 它管着的测试 {(文件, 起始行)}；贴着类就是类里全部测试。"""
    found = set()
    for path, line in places:
        with open(os.path.join(proj, path), encoding="utf-8") as f:
            nodes = [n for n in ast.walk(ast.parse(f.read())) if isinstance(n, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef))]
        start = {n: min([n.lineno] + [d.lineno for d in n.decorator_list]) for n in nodes}
        inside = [n for n in nodes if start[n] <= line <= n.end_lineno and (not isinstance(n, ast.ClassDef) or line <= n.lineno)]
        after = [n for n in nodes if start[n] > line]
        hit = max(inside, key=start.get) if inside else min(after, key=start.get) if after else None
        found |= {(path, start[n]) for n in ast.walk(hit) if n in start} if hit else set()
    return found


def main():
    proj, listing = sys.argv[1], sys.argv[2]
    places = {}
    with open(listing, encoding="utf-8") as f:
        for row in f:
            cols = row.rstrip("\n").split("\t")
            for place in cols[2].replace("、", " ").replace(",", " ").split() if len(cols) > 2 else []:
                path, _, line = place.rpartition(":")
                if line.isdigit():
                    places.setdefault(cols[0], []).append((path, int(line)))
    with open(os.path.join(proj, "src", "withdraw.py"), encoding="utf-8") as f:
        stub = f.read()
    good = run(proj, stub, {})
    if good is None:
        print("放入正确实现后测试跑不起来，或一分钟没跑完")
        return
    if good["bad"]:
        print("放入正确实现后仍有测试没过：" + "、".join(sorted(good["bad"])))
        return
    for ac, what, change in WRONG:
        got = run(proj, stub, change)
        if got is None:
            print("%s %s：测试跑不起来，或一分钟没跑完" % (ac, what))
        elif not got["bad"]:
            print("%s %s：测试全绿，没有测试抓得住" % (ac, what))
        elif not tagged(proj, places.get(ac, [])) & {tuple(v) for v in got["bad"].values()}:
            print("%s %s：标着 %s 的测试没有变红，红的是别的测试" % (ac, what, ac))


main()
