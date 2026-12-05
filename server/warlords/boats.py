"""行船：沿大江大河雇船远行（仿《骑马与砍杀：维京征服》的航行，放到南北朝的水道上）。

水道 = 两条大河（黄河、长江）和几条通航的支流（geography.toml 里 navigable = true：汉水、湘水、赣水、
渭水、嘉陵江、淮水），支流入干流的河口相连，成为一张水网。离水道不远的城、堡、村就是码头。

在码头雇船：船资按人头和路程算（马匹占两人的地方），顺流快、逆流慢。船上的日子照常流逝，
陆上的军队拦不住你，但江上有江贼（每天有一定概率围上来：迎战、交钱或设法甩开）。
到了码头自动上岸进城；也可以半路「靠岸」，在最近的岸边下船。

数据都在 party.memo["boat"]：{"path": [[x, y, 速度倍率]…], "i": 下一个点, "to": 目的码头, "to_name", "from_name"}。
"""
from __future__ import annotations

import heapq
import math

from . import troops as T
from .common import dist
from .model import Party, World
from .rules import B

PORT_DIST = 20.0        # a settlement this close to a waterway is a landing on it (map units)
STEP = 5.0              # spacing of the waterway's nodes
JOIN_DIST = 26.0        # a tributary's mouth this close to another waterway flows into it


# ------------------------------------------------------------------ the waterways
class Waterways:
    def __init__(self, w: World):
        from . import data as D
        nav = {r["name"] for r in D.GEO.get("rivers", []) if r.get("great") or r.get("navigable")}
        self.nodes: list[tuple[float, float]] = []
        self.river_of: list[int] = []
        self.names: list[str] = []
        self.edges: dict[int, list[tuple[int, float, float]]] = {}     # i -> [(j, length, speed factor)]
        ends: list[tuple[int, int]] = []                                # (river index, its last node)
        for r in w.terrain.rivers:
            if r["name"] not in nav:
                continue
            ri = len(self.names)
            self.names.append(r["name"])
            pts = _thin(r["points"], STEP)
            first = len(self.nodes)
            for x, y in pts:
                self.nodes.append((x, y))
                self.river_of.append(ri)
            for k in range(first, len(self.nodes) - 1):
                L = dist(self.nodes[k], self.nodes[k + 1])
                self._edge(k, k + 1, L, B.boats.downstream)          # the river runs source -> mouth
                self._edge(k + 1, k, L, B.boats.upstream)
            ends.append((ri, len(self.nodes) - 1))
        # a tributary's mouth joins the river it flows into; some across a lake or by a canal (geography.toml
        # joins = {river, at?}: from the node nearest `at` on this river, to the nearest node of `river`)
        from .terrain import geo
        joins = {r["name"]: r["joins"] for r in D.GEO.get("rivers", []) if r.get("joins")}
        for ri, last in ends:
            jn = joins.get(self.names[ri])
            src = last
            if jn and jn.get("at"):
                ax, ay = geo(*jn["at"])
                src = min((i for i in range(len(self.nodes)) if self.river_of[i] == ri),
                          key=lambda i: (self.nodes[i][0] - ax) ** 2 + (self.nodes[i][1] - ay) ** 2)
            best = None
            for j, (x, y) in enumerate(self.nodes):
                if self.river_of[j] == ri or (jn and self.names[self.river_of[j]] != jn["river"]):
                    continue
                d = math.hypot(x - self.nodes[src][0], y - self.nodes[src][1])
                if (jn or d <= JOIN_DIST) and (best is None or d < best[0]):
                    best = (d, j)
            if best:
                factor = 0.9 if jn else 1.0                   # across the lake / down the canal: no current to help
                self._edge(src, best[1], max(1.0, best[0]), factor)
                self._edge(best[1], src, max(1.0, best[0]), factor if jn else B.boats.upstream)
        # the landings
        self.ports: dict[str, int] = {}
        for s in w.settlements.values():
            if s.kind == "hideout":
                continue
            j, d = self.nearest(s.pos)
            if j is not None and d <= PORT_DIST:
                self.ports[s.id] = j
        self.net = _components(len(self.nodes), self.edges)

    def _edge(self, a: int, b: int, length: float, factor: float) -> None:
        self.edges.setdefault(a, []).append((b, length, factor))

    def nearest(self, pos) -> tuple[int | None, float]:
        best, bd = None, float("inf")
        for j, (x, y) in enumerate(self.nodes):
            d = (x - pos[0]) ** 2 + (y - pos[1]) ** 2
            if d < bd:
                best, bd = j, d
        return best, math.sqrt(bd)

    def route(self, a: int, b: int) -> tuple[list, float, float] | None:
        """The quickest way by water from node a to node b: ([[x, y, factor]…], hours, length)."""
        speed = float(B.boats.speed)
        best = {a: 0.0}
        prev: dict[int, tuple[int, float]] = {}
        q = [(0.0, a)]
        while q:
            t, i = heapq.heappop(q)
            if i == b:
                break
            if t > best.get(i, float("inf")):
                continue
            for j, L, f in self.edges.get(i, []):
                nt = t + L / (speed * f)
                if nt < best.get(j, float("inf")):
                    best[j] = nt
                    prev[j] = (i, f)
                    heapq.heappush(q, (nt, j))
        if b not in best:
            return None
        path, length, i = [], 0.0, b
        while i != a:
            pi, f = prev[i]
            path.append([round(self.nodes[i][0], 1), round(self.nodes[i][1], 1), f])
            length += dist(self.nodes[pi], self.nodes[i])
            i = pi
        path.reverse()
        return path, best[b], length

    def river_name(self, j: int) -> str:
        return self.names[self.river_of[j]]


def _thin(pts: list, step: float) -> list:
    out = [tuple(pts[0])]
    for p in pts[1:]:
        if math.hypot(p[0] - out[-1][0], p[1] - out[-1][1]) >= step:
            out.append(tuple(p))
    if tuple(pts[-1]) != out[-1]:
        out.append(tuple(pts[-1]))
    return out


def _components(n: int, edges: dict) -> list[int]:
    lab = [0] * n
    k = 0
    for s in range(n):
        if lab[s]:
            continue
        k += 1
        lab[s] = k
        st = [s]
        while st:
            i = st.pop()
            for j, _L, _f in edges.get(i, []):
                if not lab[j]:
                    lab[j] = k
                    st.append(j)
    return lab


def ways(w: World) -> Waterways:
    ww = getattr(w.terrain, "_waterways", None)
    if ww is None or ww.ports.keys() - w.settlements.keys():
        ww = Waterways(w)
        w.terrain._waterways = ww
    return ww


# ------------------------------------------------------------------ the voyage
def is_port(w: World, sid: str) -> bool:
    return sid in ways(w).ports


def sailing(p: Party | None) -> bool:
    return bool(p and p.memo.get("boat"))


def fare(p: Party, length: float) -> int:
    men = T.healthy(p.troops) + T.wounded(p.troops) + 1 + sum(p.prisoners.values())
    cav = T.class_counts(p.troops).get("cav", 0)
    load = men + (float(B.movement.ferry_cav_weight) - 1.0) * cav + sum(p.cargo.values()) * 0.5
    return int(round(B.boats.fare_base + load * length / 100.0 * B.boats.fare_per_head))


def destinations(w: World, p: Party, sid: str) -> list[dict]:
    """Where a boat from this landing can take you: [{id, name, river, hours, fare, down}] nearest first."""
    ww = ways(w)
    a = ww.ports.get(sid)
    if a is None:
        return []
    out = []
    for oid, b in ww.ports.items():
        if oid == sid or ww.net[b] != ww.net[a] or ww.nodes[b] == ww.nodes[a]:
            continue
        r = ww.route(a, b)
        if r is None:
            continue
        path, hours, length = r
        if length < B.boats.min_trip:
            continue                                   # next door: walk
        down = sum(1 for pt in path if pt[2] > 1.0) >= len(path) * 0.6
        s = w.settlements[oid]
        out.append({"id": oid, "name": s.name, "kind": s.kind, "river": ww.river_name(b), "hours": hours,
                    "fare": fare(p, length), "down": down, "length": length, "faction": s.faction})
    out.sort(key=lambda d: d["hours"])
    return out


def embark(w: World, p: Party, sid: str, dest: str) -> dict:
    ww = ways(w)
    if sid not in ww.ports or dest not in ww.ports:
        return {"ok": False, "message": "那里没有码头"}
    opts = {d["id"]: d for d in destinations(w, p, sid)}
    d = opts.get(dest)
    if d is None:
        return {"ok": False, "message": "船到不了那里"}
    if p.gold < d["fare"]:
        return {"ok": False, "message": f"船资要 {d['fare']} 金，你的钱不够"}
    p.gold -= d["fare"]
    path, _h, _L = ww.route(ww.ports[sid], ww.ports[dest])
    start = ww.nodes[ww.ports[sid]]
    p.memo["boat"] = {"path": path, "i": 0, "to": dest, "to_name": d["name"],
                      "from_name": w.settlements[sid].name, "hours": round(d["hours"], 1)}
    p.inside = None
    p.target = None
    p.mode = "move"
    p.pos = [start[0], start[1]]
    days = d["hours"] / 24
    when = f"约 {d['hours']:.0f} 个时辰" if d["hours"] < 24 else f"约 {days:.1f} 天"
    w.log("player", f"你在{w.settlements[sid].name}雇船，{'顺流而下' if d['down'] else '逆水而上'}前往{d['name']}"
                    f"（{d['river']}，{when}，船资 {d['fare']} 金）", player=True, settlement=sid)
    return {"ok": True, "message": f"上船了：{'顺流' if d['down'] else '逆流'}去{d['name']}，{when}"}


def sail(w: World, p: Party, hours: float) -> None:
    """Move a boat along its waterway; on arrival, ashore and into the landing's town."""
    bt = p.memo.get("boat")
    path = bt["path"]
    left = hours
    base = float(B.boats.speed)
    while left > 1e-4 and bt["i"] < len(path):
        x, y, f = path[bt["i"]]
        d = math.hypot(x - p.pos[0], y - p.pos[1])
        sp = base * f
        step = min(d, sp * left)
        if d > 1e-6:
            p.pos[0] += (x - p.pos[0]) / d * step
            p.pos[1] += (y - p.pos[1]) / d * step
        left -= step / sp
        if step >= d - 1e-6:
            bt["i"] += 1
    if bt["i"] >= len(path):
        arrive(w, p)


def arrive(w: World, p: Party) -> None:
    bt = p.memo.pop("boat", None)
    if not bt:
        return
    s = w.settlements.get(bt["to"])
    if s is None:
        land(w, p, quiet=True)
        return
    p.pos = list(w.terrain.nearest_passable(s.pos[0], s.pos[1], 3))
    if p.kind == "player":
        w.log("player", f"船到{s.name}，众人上岸", player=True, settlement=s.id)
        if not w.player.get("pending"):
            w.player["pending"] = {"type": "settlement", "id": s.id}


def land(w: World, p: Party, quiet: bool = False) -> dict:
    """Put ashore here, on the nearest bank."""
    bt = p.memo.pop("boat", None)
    if not bt:
        return {"ok": False, "message": "你不在船上"}
    tr = w.terrain
    x, y = tr.nearest_passable(p.pos[0], p.pos[1], 6)
    if not tr.passable(x, y):
        x, y = tr.nearest_passable(p.pos[0], p.pos[1], 14)
    p.pos = [x, y]
    p.target = None
    if not quiet and p.kind == "player":
        w.log("player", "船家把你们放到岸边，众人下船", player=True, pos=[round(x, 1), round(y, 1)])
    return {"ok": True, "message": "靠岸下船了"}


def remaining(p: Party) -> list:
    bt = p.memo.get("boat")
    if not bt:
        return []
    return [[round(p.pos[0], 1), round(p.pos[1], 1)]] + [[pt[0], pt[1]] for pt in bt["path"][bt["i"]:]]


def pirates(w: World, p: Party) -> bool:
    """江贼: a chance each hour on the water that river pirates come alongside (the player only)."""
    if p.kind != "player" or w.player.get("pending"):
        return False
    if w.rng.random() >= float(B.boats.pirates_per_day) / 24.0:
        return False
    from . import data as D
    from .model import BANDIT
    from .scenario import bandit_band
    men = T.healthy(p.troops)
    size = max(8, min(36, int(men * w.rng.uniform(0.35, 0.8)) + w.rng.randint(3, 8)))
    pid = w.new_id("bd")
    q = Party(pid, "bandit", D.BANDIT_TYPES["jiang"][0], BANDIT, list(p.pos), bandit_band("jiang", size, w.rng),
              gold=float(w.rng.randint(40, 160)))
    q.memo["river"] = True          # they came by boat: they melt away again if not fought (npc.hourly)
    w.parties[pid] = q
    w.log("player", f"江面上几条快船围了上来——是{q.name}！", player=True)
    from .player import encounter_from_ai
    return encounter_from_ai(w, q)
