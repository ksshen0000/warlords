"""Continuous movement over the terrain (flow fields for places, direct lines nearby)."""
from __future__ import annotations

import math
from copy import copy

from .model import Party, World, party_speed
from .terrain import NC
from . import troops as T
from .rules import B

ARRIVE = 3.0       # distance at which a place counts as reached
CONTACT = 4.5      # distance at which two parties engage


def set_place(p: Party, place: str) -> None:
    p.target = {"kind": "place", "id": place}
    p.mode = "move"


def set_party(p: Party, other: str, mode: str = "chase") -> None:
    p.target = {"kind": "party", "id": other}
    p.mode = mode


def set_point(p: Party, x: float, y: float, mode: str = "move") -> None:
    p.target = {"kind": "point", "pos": [x, y]}
    p.mode = mode


def stop(p: Party) -> None:
    p.target = None
    if p.mode in ("move", "chase", "flee", "follow"):
        p.mode = "idle"


def target_pos(w: World, p: Party):
    t = p.target
    if not t:
        return None
    if t["kind"] == "place":
        return w.terrain.places.get(t["id"])
    if t["kind"] == "party":
        q = w.parties.get(t["id"])
        if not q or not q.alive:
            return None
        if q.inside:
            s = w.settlements.get(q.inside)      # "__captive" etc. = unreachable
            return tuple(s.pos) if s else None
        return tuple(q.pos)
    return tuple(t["pos"])


def arrived(w: World, p: Party) -> bool:
    tp = target_pos(w, p)
    if tp is None:
        return False
    lim = CONTACT if p.target["kind"] == "party" else ARRIVE
    return math.hypot(tp[0] - p.pos[0], tp[1] - p.pos[1]) <= lim


def _nearest_place(w: World, pos) -> str:
    best, bd = None, float("inf")
    for pid, pp in w.terrain.places.items():
        s = w.settlements.get(pid)
        if s is not None and s.kind == "hideout" and not s.active:
            continue
        d = (pp[0] - pos[0]) ** 2 + (pp[1] - pos[1]) ** 2
        if d < bd:
            best, bd = pid, d
    return best


def _goal(w: World, p: Party, look: int = 4):
    t = p.target
    tr = w.terrain
    x, y = p.pos
    if t["kind"] == "place":
        return tr.waypoint(t["id"], x, y, look)
    tp = target_pos(w, p)
    if tp is None:
        return None
    if math.hypot(tp[0] - x, tp[1] - y) < 160 and tr.line_passable(x, y, tp[0], tp[1]):
        return tp
    if p.kind == "player" and t["kind"] == "point":
        return _path_goal(w, p, tp, look)
    # route via the flow field of the place nearest the target
    key = (round(tp[0] / 40), round(tp[1] / 40))
    if p.memo.get("route_key") != key:
        p.memo["route_key"] = key
        p.memo["route_place"] = _nearest_place(w, tp)
    return tr.waypoint(p.memo["route_place"], x, y, look)


def _path_goal(w: World, p: Party, tp, look: int):
    """Your click on open ground: a real path to that very spot (A* on the nav grid: roads, ferries,
    round the mountains), not the way to whichever town is nearest to it. Heads for the farthest path
    point in plain sight."""
    from .terrain import _astar
    tr = w.terrain
    x, y = p.pos
    key = [round(tp[0], 1), round(tp[1], 1)]
    if p.memo.get("path_to") != key:
        p.memo["path_to"] = key
        cells = _astar(tr, tr.ncell(x, y), tr.ncell(tp[0], tp[1]))
        p.memo["path"] = [list(tr.ncenter(c)) for c in cells[1:]]
    path = p.memo.get("path") or []
    if path:                                  # drop what is behind us: up to the nearest path point
        k = min(range(min(len(path), 40)), key=lambda i: (path[i][0] - x) ** 2 + (path[i][1] - y) ** 2)
        if math.hypot(path[k][0] - x, path[k][1] - y) < 6.0:
            k += 1
        del path[:k]
    if not path:
        return tp
    best = path[0]
    for q in path[1:look * 3]:
        if tr.line_passable(x, y, q[0], q[1]):
            best = q
        else:
            break
    return tuple(best)


def _crossing(w: World, p: Party) -> bool:
    """Is the way really across the great river (destination on the other bank), not just along it?"""
    tp = target_pos(w, p)
    if tp is None:
        return True
    here = bank_near(w.terrain, p.pos[0], p.pos[1])
    there = bank_near(w.terrain, tp[0], tp[1])
    if not here or not there:
        return True
    return here != there


def bank_near(tr, x: float, y: float) -> int:
    """The bank (Terrain.bank) at a point, or of the nearest land cell if the point is on the water's edge."""
    from .terrain import NW, NH
    c = tr.ncell(x, y)
    if tr.bank[c]:
        return tr.bank[c]
    cx, cy = c % NW, c // NW
    for r in (1, 2):
        for dy in range(-r, r + 1):
            for dx in range(-r, r + 1):
                nx, ny = cx + dx, cy + dy
                if 0 <= nx < NW and 0 <= ny < NH and tr.bank[ny * NW + nx]:
                    return tr.bank[ny * NW + nx]
    return 0


def ferry_hours(p: Party) -> float:
    """Hours to ferry a party over a great river: the boats carry so many men an hour, a horse
    takes the room of two (balance.toml [movement] ferry_*)."""
    m = B.movement
    men = T.healthy(p.troops) + T.wounded(p.troops) + 1
    cav = T.class_counts(p.troops).get("cav", 0)
    load = men + (float(m.ferry_cav_weight) - 1.0) * cav
    return min(float(m.ferry_max_hours), float(m.ferry_base_hours) + load / float(m.ferry_men_per_hour))


def march_plan(w: World, p: Party | None) -> list:
    """Time-stamped ground positions for the unspent part of this campaign hour."""
    if not p or not p.target or p.inside or p.memo.get("boat") or w.player.get("pending"):
        return []
    spent = p.memo.get("march_spent", 0.0)
    # Run the same terrain, path and ferry rules without moving the live party,
    # consuming its path, or announcing a ferry before the player reaches it.
    preview = copy(p)
    preview.pos = list(p.pos)
    preview.memo = p.memo.copy()
    if "path" in preview.memo:
        preview.memo["path"] = list(preview.memo["path"])
    scene = copy(w)
    scene.events = []
    trace = [[spent, *p.pos]]
    move(scene, preview, 1.0 - spent, trace)
    if trace[-1][0] < 1.0:
        trace.append([1.0, *preview.pos])
    return trace


def advance_to_turn(w: World, p: Party, phase: float) -> None:
    """Spend only elapsed movement time. Successive orders share the same hour."""
    spent = p.memo.get("march_spent", 0.0)
    if not p.target or p.inside or p.memo.get("boat") or not spent < phase <= 1.0:
        return
    move(w, p, phase - spent)
    p.memo["march_spent"] = phase


def move(w: World, p: Party, hours: float = 1.0, trace: list | None = None) -> None:
    if p.memo.get("boat"):
        from .boats import sail
        sail(w, p, hours)                      # afloat: down (or up) the river, not over the land
        return
    if p.inside or not p.target or p.mode in ("siege", "raid", "idle"):
        return
    tr = w.terrain
    base = party_speed(w, p)
    left = hours
    for _ in range(16):
        if left <= 1e-4 or arrived(w, p):
            break
        goal = _goal(w, p)
        if goal is None:
            stop(p)
            break
        dx, dy = goal[0] - p.pos[0], goal[1] - p.pos[1]
        d = math.hypot(dx, dy)
        if d < 1e-3:
            tp = target_pos(w, p)
            if tp is not None and math.hypot(tp[0] - p.pos[0], tp[1] - p.pos[1]) < NC * 2:
                p.pos[0], p.pos[1] = tp[0], tp[1]      # the last few steps clip a blocked corner: just get there
            elif p.target.get("kind") == "point" and not arrived(w, p):
                stop(p)          # the point can't be reached from here (across a river…): pick another
            break
        sp = base * max(0.25, tr.speed_at(*p.pos))
        step = min(d, NC * 0.9, sp * left)
        nx, ny = p.pos[0] + dx / d * step, p.pos[1] + dy / d * step
        if not tr.passable(nx, ny):
            # cutting a corner clipped a blocked cell (river bank, ford, mountain edge): follow the
            # flow field one cell at a time instead of snapping back (which made parties jitter in place)
            g1 = _goal(w, p, 1)
            if g1 is not None:
                dx1, dy1 = g1[0] - p.pos[0], g1[1] - p.pos[1]
                d1 = math.hypot(dx1, dy1)
                if d1 > 1e-3:
                    s1 = min(d1, step)
                    nx, ny = p.pos[0] + dx1 / d1 * s1, p.pos[1] + dy1 / d1 * s1
            if not tr.passable(nx, ny):
                # slide along the obstacle: move on one axis only (whichever gets closer to the goal)
                ux, uy = dx / d * step, dy / d * step
                opts = [(p.pos[0] + ux, p.pos[1]), (p.pos[0], p.pos[1] + uy)]
                opts = [o for o in opts if tr.passable(*o)]
                if opts:
                    nx, ny = min(opts, key=lambda o: math.hypot(goal[0] - o[0], goal[1] - o[1]))
                else:
                    nx, ny = tr.nearest_passable(nx, ny, 2)
                    if not tr.passable(nx, ny):
                        break
        here = tr.ferry[tr.ncell(p.pos[0], p.pos[1])]
        fid = tr.ferry[tr.ncell(nx, ny)]
        if fid and fid != here and p.memo.get("ferried") != fid and _crossing(w, p):
            # at the landing of a great river's ferry: wait for the boats before crossing
            need = p.memo.get("ferry_wait")
            if need is None or p.memo.get("ferry_at") != fid:
                need = ferry_hours(p)
                p.memo["ferry_at"] = fid
                if p.kind == "player":
                    name = tr.fords[fid - 1][2] or "渡口"
                    w.log("player", f"你在{name}等船渡河，人马要分批摆渡，约需 {need:.0f} 小时", player=True)
            use = min(left, need)
            left -= use
            need -= use
            if trace is not None:
                trace.append([1.0 - left, *p.pos])
            if need > 1e-4:
                p.memo["ferry_wait"] = need
                break
            p.memo.pop("ferry_wait", None)
            p.memo["ferried"] = fid
            continue
        if not fid and not here:
            p.memo.pop("ferry_wait", None)
            done = p.memo.get("ferried")
            if done and math.hypot(tr.fords[done - 1][0] - nx, tr.fords[done - 1][1] - ny) > 40:
                p.memo.pop("ferried", None)     # well clear of that landing (not just wandering along the bank)
        p.pos[0], p.pos[1] = nx, ny
        left -= step / sp
        if trace is not None:
            trace.append([1.0 - left, *p.pos])


def flee_from(w: World, p: Party, threat_pos, safe_place: str | None) -> None:
    """Run to a safe place if it isn't behind the threat, otherwise straight away."""
    if safe_place:
        sp = w.terrain.places[safe_place]
        to_safe = (sp[0] - p.pos[0], sp[1] - p.pos[1])
        to_threat = (threat_pos[0] - p.pos[0], threat_pos[1] - p.pos[1])
        if to_safe[0] * to_threat[0] + to_safe[1] * to_threat[1] <= 0 or \
                math.hypot(*to_safe) < math.hypot(*to_threat):
            p.target = {"kind": "place", "id": safe_place}
            p.mode = "flee"
            return
    dx, dy = p.pos[0] - threat_pos[0], p.pos[1] - threat_pos[1]
    d = math.hypot(dx, dy) or 1.0
    tr = w.terrain
    for ang in (0, 0.5, -0.5, 1.0, -1.0, 1.5, -1.5):
        c, s = math.cos(ang), math.sin(ang)
        vx, vy = (dx * c - dy * s) / d, (dx * s + dy * c) / d
        tx, ty = p.pos[0] + vx * 60, p.pos[1] + vy * 60
        if tr.passable(tx, ty) and tr.line_passable(p.pos[0], p.pos[1], tx, ty):
            set_point(p, tx, ty, "flee")
            return
    if safe_place:
        p.target = {"kind": "place", "id": safe_place}
        p.mode = "flee"
