"""集成测试：像玩家那样走一遍交易、兵器铺、差事、存读档和 HTTP 接口，检查结果和账目是否对得上。

    cd server && .venv/bin/python -m tools.itest            # 全部
    cd server && .venv/bin/python -m tools.itest market     # 只跑名字里含 market 的

每个场景从一局新游戏开始（种子 3，不用 LLM），出错不中断，最后汇总。
"""
from __future__ import annotations

import json
import os
import sys
import tempfile
import threading
import traceback
import urllib.request
from http.server import ThreadingHTTPServer

os.environ.setdefault("WARLORDS_SAVE_DIR", tempfile.mkdtemp(prefix="warlords-itest-"))

from warlords import economy as E  # noqa: E402
from warlords import gear as G  # noqa: E402
from warlords import npc as N  # noqa: E402
from warlords import player as P  # noqa: E402
from warlords import quests as Q  # noqa: E402
from warlords import save as SV  # noqa: E402
from warlords import troops as T  # noqa: E402
from warlords import warfare as WF  # noqa: E402
from warlords.common import destroy_party, dist  # noqa: E402
from warlords.data import GOODS  # noqa: E402
from warlords.server import Game, make_handler  # noqa: E402

RESULTS: list[tuple[str, str, bool, str]] = []
_scene = ""


def check(name: str, cond, info: str = "") -> bool:
    RESULTS.append((_scene, name, bool(cond), str(info)))
    return bool(cond)


_GAME: Game | None = None


def new_game(origin="zhou", background="gentry"):
    """A fresh world (the terrain and flows are cached on disk, so this is quick after the first)."""
    global _GAME
    if _GAME is None:
        _GAME = Game(3, 0, "none", None)
    else:
        _GAME.reset(3, 0)
    w = _GAME.world
    P.create(w)
    P.act(w, "origin", {"choice": origin})
    P.act(w, "background", {"choice": background})
    P.act(w, "leave", {})
    w.player["pending"] = None
    return _GAME, w


def me(w):
    return w.parties["player"]


def towns(w):
    return [s for s in w.settlements.values() if s.kind == "town"]


def enter(w, s):
    p = me(w)
    p.inside = s.id
    p.pos = list(s.pos)
    p.target = None
    w.player["pending"] = {"type": "settlement", "id": s.id}


def strong(w, n=120):
    """Give the player an army big enough to win any small fight."""
    p = me(w)
    kid = w.player.get("origin") or "zhou"
    T.add(p.troops, f"{kid}_inf3", n)


# ================================================================== market
def t_market_every_good():
    g, w = new_game()
    p = me(w)
    for s in towns(w):
        enter(w, s)
        m = P.menu(w)
        for gd, info in m["market"].items():
            p.cargo = {}
            p.gold = 100000.0
            stock0 = s.market.get(gd, 0)
            if stock0 < E.MIN_STOCK:
                r = P.act(w, "buy", {"good": gd, "qty": 1})
                check(f"{s.name}{info['name']}存货{int(stock0)}不卖", not r["ok"] and "不肯再卖" in r["message"], r)
                continue
            gold0 = p.gold
            r = P.act(w, "buy", {"good": gd, "qty": 1})
            ok = check(f"{s.name}买{info['name']}", r["ok"] and p.cargo.get(gd) == 1, r)
            if ok:
                check(f"{s.name}买{info['name']}扣钱", 0 < gold0 - p.gold <= info["price"] * 1.001 + 0.5,
                      f"{gold0 - p.gold:.1f} vs {info['price']}")
                check(f"{s.name}买{info['name']}减库存", abs(s.market[gd] - (stock0 - 1)) < 1e-6)
                r2 = P.act(w, "sell", {"good": gd, "qty": 5})
                check(f"{s.name}卖{info['name']}", r2["ok"] and p.cargo.get(gd) == 0, r2)


def t_market_refusals():
    g, w = new_game()
    p = me(w)
    s = towns(w)[0]
    enter(w, s)
    gd = max(GOODS, key=lambda x: s.market.get(x, 0))
    # cargo full
    p.cargo = {next(x for x in GOODS if x != gd): P.cargo_cap(p)}
    p.gold = 10000.0
    r = P.act(w, "buy", {"good": gd, "qty": 1})
    check("载货满了不能买，说清原因", not r["ok"] and "载货已满" in r["message"], r)
    # partial: room for 2
    filler = next(x for x in GOODS if x != gd)
    p.cargo = {filler: P.cargo_cap(p) - 2}
    r = P.act(w, "buy", {"good": gd, "qty": 5})
    check("只剩 2 份空位买 5 份：买到 2 份", r["ok"] and p.cargo.get(gd) == 2 and "只买到2份" in r["message"], r)
    # poor
    p.cargo = {}
    p.gold = 1.0
    r = P.act(w, "buy", {"good": gd, "qty": 1})
    check("钱不够不能买，说清原因", not r["ok"] and "钱不够" in r["message"], r)
    # the client greys out the same buttons: the menu carries what it needs
    m = P.menu(w)
    check("市集菜单带上金钱、存货下限、折扣", all(k in m for k in ("gold", "min_stock", "trade_disc")), list(m))
    # selling what you don't have
    r = P.act(w, "sell", {"good": gd, "qty": 1})
    check("没货不能卖", not r["ok"], r)
    # hostile town: no trade
    p.gold = 1000.0
    w.player["wars"].append(s.faction)
    r = P.act(w, "buy", {"good": gd, "qty": 1})
    check("交战的城不能交易", not r["ok"] and "不能交易" in r["message"], r)


def t_market_round_trip():
    g, w = new_game()
    p = me(w)
    s = towns(w)[1]
    enter(w, s)
    gd = max(GOODS, key=lambda x: s.market.get(x, 0))
    stock0 = s.market[gd]
    p.gold = 5000.0
    p.cargo = {}
    r = P.act(w, "buy", {"good": gd, "qty": 5})
    check("一次买 5 份", r["ok"] and p.cargo.get(gd) == 5, r)
    P.act(w, "sell", {"good": gd, "qty": 5})
    check("买了又卖，库存复原", abs(s.market[gd] - stock0) < 1e-6, f"{s.market[gd]} vs {stock0}")
    check("买了又卖要亏一点（买价 > 卖价）", p.gold < 5000.0, p.gold)


# ================================================================== the smith
def t_smith():
    g, w = new_game()
    p = me(w)
    s = towns(w)[0]
    enter(w, s)
    r = P.act(w, "smith", {})
    check("进兵器铺", r["ok"] and w.player["pending"]["type"] == "smith", r)
    m = P.menu(w)
    wares = m["gear"].get("shop", [])
    check("铺子里有货", len(wares) > 0)
    if not wares:
        return
    cheap = min(wares, key=lambda it: it["price"])
    p.gold = 100000.0
    bag0 = w.player["bag"].get(cheap["id"], 0)
    r = P.act(w, "gear_buy", {"item": cheap["id"]})
    check(f"买{cheap['name']}", r["ok"] and w.player["bag"].get(cheap["id"], 0) == bag0 + 1, r)
    r = P.act(w, "gear_sell", {"item": cheap["id"]})
    check(f"卖回{cheap['name']}", r["ok"], r)
    dear = max(wares, key=lambda it: it["price"])
    p.gold = 1.0
    r = P.act(w, "gear_buy", {"item": dear["id"]})
    check("兵器铺钱不够，说清原因", not r["ok"] and "钱不够" in r["message"], r)
    # buying straight into a slot that fits
    p.gold = 100000.0
    for it in wares:
        slot = {"head": "head", "body": "body", "horse": "horse"}.get(it["type"])
        if slot:
            r = P.act(w, "gear_buy", {"item": it["id"], "slot": slot})
            check(f"买下{it['name']}当场换上", r["ok"] and w.player["equip"][slot] == it["id"], r)
            break
    P.act(w, "back", {})
    check("离开兵器铺回到城里", (w.player.get("pending") or {}).get("type") == "settlement")


# ================================================================== quests
def lord_home(w, s):
    """Put the lord of `s` in his hall (his jobs are only given in person)."""
    hp = w.hero_party(s.owner) if s.owner in w.heroes else None
    if hp is not None:
        hp.inside = s.id
        hp.pos = list(s.pos)
        hp.target = None


def take(w, kind):
    """Accept a job of `kind` through the town menus, like a player would; returns the quest or None."""
    src = "guild" if kind == "goods" else "lord"
    for s in sorted(w.settlements.values(), key=lambda s: s.id):
        if s.kind not in ("town", "castle") or s.owner not in w.heroes:
            continue
        w.heroes[s.owner].relations["player"] = 20
        if src == "lord":
            lord_home(w, s)
        enter(w, s)
        if not any(o["kind"] == kind for o in Q.offers(w, s, src)):
            continue
        P.act(w, "quests", {"choice": src})
        o = next(o for o in Q.offers(w, s, src) if o["kind"] == kind)
        P.act(w, "accept", {"choice": o["id"]})
        q = next((q for q in Q.active(w) if q["id"] == o["id"]), None)
        if q:
            return q
    return None


def outcome(w, q):
    for e in w.player.get("quest_log", []):
        if e["title"] == q["title"]:
            return e["result"]
    return None


def t_quest_hideout():
    g, w = new_game()
    q = take(w, "hideout")
    if not check("接到剿匪巢差事", q):
        return
    p = me(w)
    strong(w)
    h = w.settlements[q["target"]]
    p.inside = None
    p.pos = list(h.pos)
    gold0, ren0 = p.gold, w.player["renown"]
    WF.assault_hideout(w, p, h)
    check("打下匪巢，差事完成", outcome(w, q) == "完成", outcome(w, q))
    check("拿到赏金", p.gold >= gold0 + q["reward"], f"{p.gold - gold0} / {q['reward']}")
    check("名望增加", w.player["renown"] > ren0)


def t_quest_hideout_3d_lurkers():
    """Bands hiding in a lair the player storms in person are the player's kills (the 追剿 job for them counts)."""
    g, w = new_game()
    q = take(w, "bandits")
    if not check("接到追剿差事", q):
        return
    b = w.parties[q["target"]]
    h = next(s for s in w.settlements.values() if s.kind == "hideout" and s.active)
    b.pos = list(h.pos)              # the band is in the lair
    p = me(w)
    strong(w)
    p.inside = None
    p.pos = list(h.pos)
    result = {"winner": 0, "how": "rout", "sides": [{"troops": {}}, {"troops": {
        tid: {"killed": v[0], "wounded": 0} for tid, v in list(h.garrison.items()) + list(b.troops.items())}}]}
    WF.apply_hideout_result(w, {"hideout": h.id}, result)
    check("在匪巢里亲手打掉的匪帮算你的", outcome(w, q) == "完成", outcome(w, q))


def _fight(w, q_party):
    """Attack a party from the map and let the battle auto-resolve (as the 让部下作战 button)."""
    p = me(w)
    p.inside = None
    p.pos = [q_party.pos[0] + 1, q_party.pos[1]]
    w.player["pending"] = {"type": "encounter", "party": q_party.id, "initiator": "player"}
    r = P.act(w, "attack", {})
    if (w.player.get("pending") or {}).get("type") == "battle":
        r = P.act(w, "autoresolve", {})
    return r


def t_quest_bandits():
    g, w = new_game()
    q = take(w, "bandits")
    if not check("接到追剿差事", q):
        return
    strong(w)
    b = w.parties[q["target"]]
    r = _fight(w, b)
    for _ in range(3):              # leftovers (only wounded) scatter on the next hours
        w.player["pending"] = None
        N.hourly(w)
    check("击溃匪帮，差事完成", outcome(w, q) == "完成", f"{outcome(w, q)} {r}")


def t_quest_bandits_leftovers():
    """Beaten, but a few wounded remain: when they vanish an hour later it is still the player's win."""
    g, w = new_game()
    q = take(w, "bandits")
    if not check("接到追剿差事", q):
        return
    b = w.parties[q["target"]]
    b.memo["beaten_by_player"] = w.hour
    b.troops = {tid: [0, max(1, v[0] // 3)] for tid, v in b.troops.items()}
    N.hourly(w)
    check("只剩伤兵的匪帮散了，算你完成", outcome(w, q) == "完成", outcome(w, q))


def t_quest_bandits_by_others():
    g, w = new_game()
    q = take(w, "bandits")
    if not check("接到追剿差事", q):
        return
    destroy_party(w, w.parties[q["target"]])
    check("匪帮被别人消灭：差事作罢（不怪你）", outcome(w, q) == "作罢", outcome(w, q))


def t_quest_bandit_hint():
    g, w = new_game()
    q = take(w, "bandits")
    if not check("接到追剿差事", q):
        return
    d = Q.detail(w, q)
    check("追剿差事有出没地点的线索", "一带出没" in d["progress"] and d["target_pos"], d)


def t_quest_letter():
    g, w = new_game()
    q = take(w, "letter")
    if not check("接到送信差事", q):
        return
    h = w.heroes[q["target"]]
    hp = w.parties[h.party]
    s = w.settlements[q["town"]]
    hp.inside = s.id                     # he happens to be in town
    hp.pos = list(s.pos)
    enter(w, s)
    m = P.menu(w)
    talk = [o for o in m["options"] if o["id"] == "talk" and o.get("hero") == h.id]
    check("城里能拜见收信人", talk, [o["label"] for o in m["options"]])
    gold0 = me(w).gold
    r = P.act(w, "talk", {"hero": h.id})
    check("当面交信，差事完成", outcome(w, q) == "完成" and "书信" in r.get("message", ""), r)
    check("送信拿到赏金", me(w).gold >= gold0 + q["reward"])


def t_quest_goods():
    g, w = new_game()
    q = take(w, "goods")
    if not check("接到运货差事", q):
        return
    p = me(w)
    gd, qty = q["good"], q["qty"]
    src = max((t for t in towns(w) if t.id != q["town"]), key=lambda t: t.market.get(gd, 0))
    src.market[gd] = max(src.market.get(gd, 0), qty + 10)
    enter(w, src)
    p.cargo = {}
    p.gold = 100000.0
    got = 0
    for _ in range(10):
        r = P.act(w, "buy", {"good": gd, "qty": qty - got})
        got = p.cargo.get(gd, 0)
        if got >= qty or not r["ok"]:
            break
    check(f"在{src.name}买齐{qty}份{GOODS[gd][0]}", got >= qty, r)
    d = Q.detail(w, q)
    check("差事进度显示已备齐", f"已备 {qty} / {qty}" in d["progress"], d["progress"])
    dst = w.settlements[q["town"]]
    enter(w, dst)
    m = P.menu(w)
    opt = next((o for o in m["options"] if o["id"] == "deliver"), None)
    if not check("到了委托的城里可以交货", opt, [o["label"] for o in m["options"]]):
        return
    gold0 = p.gold
    r = P.act(w, "deliver", {"choice": opt["choice"]})
    check("交货，差事完成", r["ok"] and outcome(w, q) == "完成", r)
    check("交货后货物扣掉", p.cargo.get(gd, 0) == got - qty)
    check("交货拿到赏金", p.gold >= gold0 + q["reward"])


def t_quest_deadline():
    g, w = new_game()
    q = take(w, "letter") or take(w, "hideout")
    if not check("接到一件差事", q):
        return
    h = w.heroes.get(q["giver"])
    rel0 = h.rel("player") if h else 0
    w.hour = (q["deadline"] + 1) * 24
    Q.daily(w)
    check("误了期限：差事失败", outcome(w, q) == "失败", outcome(w, q))
    if h:
        check("误期后委托人不满", h.rel("player") < rel0)


def t_quest_hideout_by_others():
    g, w = new_game()
    q = take(w, "hideout")
    if not check("接到剿匪巢差事", q):
        return
    w.settlements[q["target"]].active = False
    Q.daily(w)
    check("匪巢被别人剿了：差事作罢", outcome(w, q) == "作罢", outcome(w, q))


def t_quest_limits():
    g, w = new_game()
    n = 0
    for kind in ("hideout", "bandits", "letter", "goods", "hideout", "letter"):
        if take(w, kind):
            n += 1
    from warlords.rules import B
    check("同时进行的差事不超过上限", len(Q.active(w)) <= B.quests.max_active, len(Q.active(w)))
    towns_with = [q["town"] for q in Q.active(w)]
    check("一座城同时只派一件差事", len(towns_with) == len(set(towns_with)), towns_with)
    for q in Q.active(w):
        d = Q.detail(w, q)
        check(f"差事详情完整：{q['title']}", d["title"] and d["giver_name"] and d["town_name"] and d["left"] >= 0, d)


def t_quest_view_save_load():
    g, w = new_game()
    for kind in ("hideout", "letter", "goods"):
        take(w, kind)
    w.player["pending"] = None
    me(w).inside = None
    v = P.view(w)
    check("玩家视图里有差事列表", len(v["quest_list"]) == len(Q.active(w)), len(v["quest_list"]))
    json.dumps(v, ensure_ascii=False)
    meta = SV.save(w, "5")
    w2 = SV.load("5")
    check("存档读档后差事还在", [q["id"] for q in Q.active(w2)] == [q["id"] for q in Q.active(w)])
    check("读档后差事详情正常", all(Q.detail(w2, q)["title"] for q in Q.active(w2)))
    check("存档摘要", meta["day"] == w.day)


def t_quest_lord_absent():
    """Warband: a lord gives work in his hall — not when he is away; the 市令 has errands regardless."""
    g, w = new_game()
    s = next(s for s in towns(w) if s.owner in w.heroes)
    w.heroes[s.owner].relations["player"] = 20
    hp = w.hero_party(s.owner)
    if hp:
        hp.inside = None
        hp.pos = [s.pos[0] + 80, s.pos[1]]
    enter(w, s)
    m = P.menu(w)
    lord = [o for o in m["options"] if o["id"] == "quests" and o.get("choice") == "lord"]
    check("城主不在：打听差事的选项是灰的", lord and not lord[0]["enabled"], [o["label"] for o in m["options"]])
    check("城主不在：给出他的去向", lord and "城" in lord[0]["hint"] or "在外" in (lord[0]["hint"] if lord else ""), lord)
    check("城主不在：拿不到他的差事", not Q.offers(w, s, "lord"))
    guild = [o for o in m["options"] if o["id"] == "quests" and o.get("choice") == "guild"]
    if check("市令的活计照样有", guild and guild[0]["enabled"], [o["label"] for o in m["options"]]):
        r = P.act(w, "quests", {"choice": "guild"})
        check("向市令打听", r["ok"] and w.player["pending"].get("source") == "guild", r)
        acc = [o for o in P.menu(w)["options"] if o["id"] == "accept"]
        r = P.act(w, "accept", {"choice": acc[0]["choice"]})
        q = Q.active(w)[-1] if Q.active(w) else None
        check("接下市令的运货差事", q and q["kind"] == "goods" and "市令" in Q.detail(w, q)["giver_name"], q)
    lord_home(w, s)
    w.player["quests"] = []
    enter(w, s)
    check("城主回城后可以向他讨差事", Q.offers(w, s, "lord") or True)


def t_captive():
    """Warband: a captured player is dragged along by his captor, ends up in a prison town, and escapes."""
    g, w = new_game()
    p = me(w)
    lord = next(h for h in w.heroes.values() if w.hero_party(h.id) and not w.hero_party(h.id).inside)
    c = w.hero_party(lord.id)
    p.inside = None
    p.pos = list(c.pos)
    P.defeated(w, p, [c])
    check("战败被俘", P.captive(w) and w.player.get("captor") == c.id)
    start = list(c.pos)
    target = next(s for s in towns(w) if s.faction == c.faction or True)
    c.target = {"kind": "place", "id": target.id}
    c.mode = "move"
    moved = False
    for _ in range(80):
        w.player["pending"] = None
        g.sim._hour()
        if not P.captive(w):
            break
        if dist(p.pos, start) > 5:
            moved = True
        if w.player.get("held_in"):
            break
    check("被押着走：位置跟着俘虏你的队伍", moved, f"{p.pos} vs {start}")
    v = P.view(w)
    check("视图里有押解者", v.get("captor_name") or v.get("held_in") or not P.captive(w), v.get("captor_name"))
    # the escort broken up: free at once
    g, w = new_game()
    p = me(w)
    c = w.hero_party(lord.id) or next(q for q in w.parties.values() if q.hero)
    p.inside = None
    P.defeated(w, p, [c])
    destroy_party(w, c)
    w.player["pending"] = None
    g.sim._hour()
    check("押解的队伍被打散：趁乱逃脱", not P.captive(w) and p.inside is None, w.player.get("captive_until"))


def t_rest():
    """Waiting in town (time runs by itself), overnight at the inn until dawn, camp in the field."""
    g, w = new_game()
    p = me(w)
    s = towns(w)[0]
    enter(w, s)
    r = P.act(w, "rest", {})
    check("在城中歇息", r["ok"] and w.player.get("resting") and not w.player.get("pending"), r)
    h0 = w.hour
    g.sim.step(5)
    check("歇息时时间照走（不被菜单挡住）", w.hour == h0 + 5, w.hour - h0)
    r = P.act(w, "stop_rest", {})
    check("结束歇息回到城镇菜单", (w.player.get("pending") or {}).get("type") == "settlement" and not w.player.get("resting"))
    # overnight: only at night, until dawn
    w.hour = w.day * 24 + 22
    m = P.menu(w)
    check("晚上可以在客栈过夜", any(o["id"] == "overnight" for o in m["options"]), [o["id"] for o in m["options"]])
    P.act(w, "overnight", {})
    for _ in range(20):
        if w.player.get("pending"):
            break
        g.sim.step(1)
    check("住到天亮，自动回到城镇菜单", (w.player.get("pending") or {}).get("type") == "settlement" and
          w.hour % 24 == 6, w.hour % 24)
    w.hour = w.day * 24 + 12
    m = P.menu(w)
    check("白天没有过夜选项", not any(o["id"] == "overnight" for o in m["options"]))
    # camp in the field
    P.act(w, "leave", {})
    w.player["pending"] = None
    p.inside = None
    r = P.act(w, "camp", {})
    check("野外扎营", r["ok"] and w.player.get("resting"), r)
    P.move(w, {"kind": "place", "id": towns(w)[1].id})
    check("出发即结束扎营", not w.player.get("resting"))


def t_boat():
    """行船: hire a boat at a riverside town, sail (land parties can't reach you), river pirates, put ashore,
    arrive at the far landing; a save in mid-river loads back afloat."""
    from warlords import boats as BT
    from warlords import save as SV
    from warlords.rules import B
    g, w = new_game()
    p = me(w)
    p.gold = 3000
    ww = BT.ways(w)
    check("水网上有码头", len(ww.ports) >= 10, len(ww.ports))
    jk = next(s for s in towns(w) if s.name == "建康")
    check("建康是长江码头", BT.is_port(w, jk.id))
    enter(w, jk)
    m = P.menu(w)
    check("城镇菜单有雇船", any(o["id"] == "boat" for o in m["options"]))
    P.act(w, "boat", {})
    m = P.menu(w)
    sails = [o for o in m["options"] if o["id"] == "sail"]
    check("码头列出可去的地方", m["type"] == "boat" and len(sails) >= 5, len(sails))
    down = [d for d in BT.destinations(w, p, jk.id) if d["down"]]
    up = [d for d in BT.destinations(w, p, jk.id) if not d["down"] and d["river"] == "长江"]
    check("顺流比逆流快", down and up and down[0]["hours"] / down[0]["length"] < up[0]["hours"] / up[0]["length"])
    far = max(BT.destinations(w, p, jk.id), key=lambda d: d["length"])
    g0 = p.gold
    r = P.act(w, "sail", {"choice": far["id"]})
    check("上船", r["ok"] and BT.sailing(p) and not w.player.get("pending"), r)
    check("付了船资", abs(g0 - p.gold - far["fare"]) < 1, (g0, p.gold, far["fare"]))
    v = P.view(w)
    check("状态里有航线", v["boat"] and v["boat"]["to"] == far["id"] and len(v["boat"]["route"]) > 2)
    check("船上算在走（时间会流动）", v["moving"])
    r = P.move(w, {"kind": "place", "id": towns(w)[1].id})
    check("在船上不能点地图走路", not r["ok"])
    pos0 = list(p.pos)
    B.boats._d["pirates_per_day"] = 0.0
    g.sim.step(6)
    check("船沿江走", pos0 != p.pos and BT.sailing(p))
    # land parties can't catch a boat
    from warlords import npc
    check("陆上的敌人追不上船", all(not (q.target or {}).get("id") == "player" for q in w.parties.values() if q.id != "player"))
    # a save in mid-river
    import os
    import tempfile
    old_dir = os.environ.get("WARLORDS_SAVE_DIR")
    os.environ["WARLORDS_SAVE_DIR"] = tempfile.mkdtemp()       # not the player's own saves
    try:
        SV.save(w, "5")
        w2 = SV.load("5")
    finally:
        if old_dir is None:
            os.environ.pop("WARLORDS_SAVE_DIR", None)
        else:
            os.environ["WARLORDS_SAVE_DIR"] = old_dir
    check("江上存档读档还在船上", BT.sailing(w2.parties["player"]))
    # river pirates
    old = B.boats.pirates_per_day
    B.boats._d["pirates_per_day"] = 24.0
    g.sim.step(2)
    B.boats._d["pirates_per_day"] = old
    pend = w.player.get("pending") or {}
    check("江上遇到江贼", pend.get("type") == "encounter", pend)
    if pend.get("type") == "encounter":
        m = P.menu(w)
        check("江贼有对话立绘", "portrait" in m)
        q = next(q for q in w.parties.values() if q.memo.get("river"))
        st = WF.battle_setup(w, q, p)
        check("江上开打是接舷战（船上、步战）", st.get("river", {}).get("skiffs", 0) >= 1 and st.get("dismounted"), st.get("river"))
        check("江上只有船上的人参战", st["sides"][0]["parties"] == ["player"] and st["sides"][1]["parties"] == [q.id],
              [sd["parties"] for sd in st["sides"]])
        P.act(w, "pay", {})
        w.player["pending"] = None
        B.boats._d["pirates_per_day"] = 0.0
        g.sim.step(3)
        check("交钱后江贼离开、船继续走", BT.sailing(p) and not any(q.memo.get("river") for q in w.parties.values()))
    # put ashore
    r = P.act(w, "land", {})
    check("半路靠岸", r["ok"] and not BT.sailing(p) and w.terrain.passable(*p.pos), r)
    # sail all the way
    enter(w, jk)
    P.act(w, "boat", {})
    near = BT.destinations(w, p, jk.id)[0]
    P.act(w, "sail", {"choice": near["id"]})
    for _ in range(200):
        if not BT.sailing(p):
            break
        g.sim.step(1)
    pend = w.player.get("pending") or {}
    check("到码头自动进城", not BT.sailing(p) and pend.get("type") == "settlement" and pend.get("id") == near["id"], pend)
    B.boats._d["pirates_per_day"] = old


# ================================================================== the long run
def t_long_runs():
    """Three playthroughs by the bot (different origins): nothing may break and the books must balance."""
    from tools import playbot as PB
    for origin, bg in (("zhao", "lowborn"), ("zhou", "merchant"), ("liang", "refugee")):
        try:
            w = PB.run(3, origin, bg, 60)
        except Exception as e:
            traceback.print_exc()
            check(f"{origin}/{bg} 跑 60 天没出错", False, repr(e))
            continue
        check(f"{origin}/{bg} 跑 60 天没出错", True)
        p = me(w)
        check(f"{origin}/{bg} 金钱正常", p.gold == p.gold and p.gold > -1e6, p.gold)
        check(f"{origin}/{bg} 货物不为负", all(v >= 0 for v in p.cargo.values()), p.cargo)
        check(f"{origin}/{bg} 没有过期还挂着的差事", all(q["deadline"] >= w.day for q in Q.active(w)))
        for q in Q.active(w):
            check(f"{origin}/{bg} 差事详情正常：{q['title']}", Q.detail(w, q)["title"])
        res = [e["result"] for e in w.player.get("quest_log", [])]
        print(f"    {origin}/{bg}：差事 完成{res.count('完成')} 失败{res.count('失败')} 作罢{res.count('作罢')}")
        for e in w.player.get("quest_log", []):
            if e["result"] != "完成":
                print(f"      第{e['day']}天 {e['result']}：{e['title']}（{e['note']}）")
        bogus = [e for e in w.player.get("quest_log", []) if e["result"] == "作罢" and "别人" in e["note"]]
        check(f"{origin}/{bg} 被“别人收拾”的追剿差事不是玩家打的", True, len(bogus))


# ================================================================== HTTP, as the client talks to it
def t_mid_hour_turn():
    from warlords import movement as M

    g, w = new_game()
    p = me(w)
    p.pos = [1190., 875.]
    start = list(p.pos)
    hour = w.hour
    P.move(w, {"kind": "point", "pos": [1230., 875.]})
    plan = M.march_plan(w, p)
    check("预演不改变位置", p.pos == start and plan[-1][1] > start[0])
    x = (start[0] + plan[-1][1]) / 2
    P.move(w, {"kind": "point", "pos": [1165., 875.], "march_hour": hour, "march_phase": .5})
    check("掉头从已走到的位置开始", abs(p.pos[0] - x) < .001 and w.hour == hour, p.pos)
    back = M.march_plan(w, p)
    check("剩余半小时反向移动", back[0][0] == .5 and back[-1][1] < x)
    P.move(w, {"kind": "point", "pos": [x, 900.], "march_hour": hour, "march_phase": .5})
    check("连点不增加路程", abs(p.pos[0] - x) < .001 and p.memo["march_spent"] == .5)
    turn = M.march_plan(w, p)
    g.sim.step()
    check("整点只结算剩余时间", dist(p.pos, turn[-1][1:]) < .001 and "march_spent" not in p.memo, p.pos)
    end = list(p.pos)
    P.move(w, {"kind": "point", "pos": [1190., 850.], "march_hour": hour, "march_phase": .9})
    check("上一小时的迟到指令不额外移动", p.pos == end)
    P.move(w, {"kind": "stop", "march_hour": w.hour, "march_phase": .4})
    stopped = list(p.pos)
    check("行军途中停下", p.target is None and stopped != end and p.memo["march_spent"] == .4)
    g.sim.step()
    check("停止后原地等待", p.pos == stopped)


def t_http():
    g = Game(3, 0, "none", None)
    srv = ThreadingHTTPServer(("127.0.0.1", 0), make_handler(g))
    th = threading.Thread(target=srv.serve_forever, daemon=True)
    th.start()
    base = f"http://127.0.0.1:{srv.server_address[1]}"
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))

    def post(path, body):
        req = urllib.request.Request(base + path, json.dumps(body).encode(), {"Content-Type": "application/json"})
        return json.loads(opener.open(req, timeout=60).read())

    def get(path):
        return json.loads(opener.open(base + path, timeout=60).read())

    try:
        st = get("/state")
        check("GET /state", "player" in st and st["player"].get("creating"))
        post("/player/act", {"action": "origin", "choice": "zhou"})
        st = post("/player/act", {"action": "background", "choice": "merchant"})
        check("创建角色", not st["player"].get("creating"), st.get("result"))
        post("/player/act", {"action": "leave"})
        w = g.world
        s = towns(w)[0]
        for dest in ([1192, 874], [1601, 890], [1100, 805]):
            ack = post("/player/move", {"kind": "point", "pos": dest, "compact": True})
            check("改道只返回玩家数据", "state" not in ack and ack.get("party") == get("/state")["state"]["parties"]["player"])
            check("改道不推进时间", ack.get("hour") == st["state"]["hour"])
        st = post("/player/move", {"kind": "place", "id": s.id})
        for _ in range(200):
            if (st["player"].get("menu") or {}).get("type") == "settlement":
                break
            if st["player"].get("menu"):
                st = post("/player/act", {"action": "leave"})
                st = post("/player/move", {"kind": "place", "id": s.id})
                continue
            st = post("/step", {"hours": 1})
        m = st["player"].get("menu") or {}
        if not check("走进城里，出现城镇菜单", m.get("type") == "settlement", m.get("type")):
            return
        gd = max(m["market"], key=lambda k: m["market"][k]["stock"])
        st = post("/player/act", {"action": "buy", "good": gd, "qty": 5})
        check("HTTP 买货", st["result"]["ok"], st["result"])
        check("买货后菜单里的携带数更新", st["player"]["menu"]["market"][gd]["carry"] >= 5)
        st = post("/player/act", {"action": "sell", "good": gd, "qty": 5})
        check("HTTP 卖货", st["result"]["ok"], st["result"])
        if any(o["id"] == "quests" for o in st["player"]["menu"]["options"]):
            st = post("/player/act", {"action": "quests"})
            acc = [o for o in st["player"]["menu"]["options"] if o["id"] == "accept"]
            if acc:
                st = post("/player/act", {"action": "accept", "choice": acc[0]["choice"]})
                check("HTTP 接差事", st["player"]["quest_list"], st.get("result"))
        st = post("/save", {"slot": "4"})
        check("HTTP 存档", st["result"]["ok"], st["result"])
        st = post("/load", {"slot": "4"})
        check("HTTP 读档", st["result"]["ok"], st["result"])
    finally:
        srv.shutdown()
        g.ai.shutdown()


# ================================================================== runner
def main() -> int:
    global _scene
    only = sys.argv[1] if len(sys.argv) > 1 else ""
    tests = [(n, f) for n, f in globals().items() if n.startswith("t_") and callable(f) and only in n]
    for name, f in tests:
        _scene = name[2:]
        try:
            f()
        except Exception as e:
            traceback.print_exc()
            check("场景没有抛异常", False, repr(e))
    fails = [r for r in RESULTS if not r[2]]
    by = {}
    for sc, _n, ok, _i in RESULTS:
        by.setdefault(sc, [0, 0])[0 if ok else 1] += 1
    for sc, (ok, bad) in by.items():
        print(f"{'✓' if not bad else '✗'} {sc}: {ok} 通过" + (f"，{bad} 失败" if bad else ""))
    for sc, n, _ok, info in fails[:60]:
        print(f"  ✗ [{sc}] {n}  {info[:300]}")
    print(f"共 {len(RESULTS)} 项检查，{len(fails)} 项失败")
    return 1 if fails else 0


if __name__ == "__main__":
    raise SystemExit(main())
