"""Set up the campaign states the story demo records (make_story.sh), as saves the recording server loads:

    slot 1  到建康：a 流民帅 from 江左 in 建康 a few weeks in, men ready for promotion, 卫晞 willing to give work
    slot 2  渡江：the same, the 芒砀山 job taken, standing outside the gate, heading north
    slot 3  称臣：the job done (in the quest log), renown enough, in 建康 with 卫晞 in the hall
    hideout.json  the 3D battle setup for storming 芒砀山 in person (tools/promo/promo_battle.tscn)

    WARLORDS_SAVE_DIR=… server/.venv/bin/python client/tools/promo/prep_story.py <server dir> <out dir>
"""
from __future__ import annotations

import json
import os
import sys

sys.path.insert(0, sys.argv[1])
out_dir = sys.argv[2]

from warlords import player as P  # noqa: E402
from warlords import quests as Q  # noqa: E402
from warlords import save as SV  # noqa: E402
from warlords import troops as T  # noqa: E402
from warlords.scenario import default_world  # noqa: E402
from warlords.sim import Simulation  # noqa: E402
from warlords.ai import AIRouter  # noqa: E402

TOWN, LORD, LAIR = "zhou0", "weixi", "hide1"      # 建康, its lord 卫晞, 芒砀山


def fresh():
    w = default_world(3)
    sim = Simulation(w, AIRouter(w, 0))
    P.act(w, "origin", {"choice": "zhou"})
    P.act(w, "background", {"choice": "refugee"})
    w.player["pending"] = None
    # a few weeks of the world going on (the player waits in his home village meanwhile)
    p = w.parties["player"]
    for _ in range(18):
        w.player["pending"] = None
        p.target = None
        sim.step(24)
    return w, sim


def in_town(w, sid=TOWN):
    p = w.parties["player"]
    s = w.settlements[sid]
    p.inside = s.id
    p.pos = list(s.pos)
    p.target = None
    p.mode = "move"
    w.player["pending"] = {"type": "settlement", "id": s.id}


def band(w):
    """The band after a few weeks of recruiting and fighting: mostly 乡勇, some ready to rise."""
    p = w.parties["player"]
    p.troops = {"zhou_t1": [22, 2], "zhou_inf2": [8, 0], "zhou_arc2": [6, 0], "zhou_inf3": [3, 0]}
    p.xp = {"zhou_t1": 30 * 9 + 12, "zhou_inf2": 40}
    p.gold = 1450.0
    w.player["renown"] = 46
    w.heroes[LORD].relations["player"] = 8
    w.settlements[LAIR].active = True


def main():
    os.makedirs(out_dir, exist_ok=True)
    w, sim = fresh()
    band(w)
    w.player.pop("quest_refused", None)
    # the lair must be on offer in 建康 today
    w.player.pop("quest_refused", None)
    for _ in range(30):                      # the jobs on offer change daily: wait for the lair to be asked
        w.settlements[LAIR].active = True
        lp = w.parties.get(w.heroes[LORD].party)
        if lp:                                # 卫晞 at home in his hall (lords give work in person)
            lp.inside, lp.pos, lp.target = TOWN, list(w.settlements[TOWN].pos), None
        in_town(w)
        offers = Q.offers(w, w.settlements[TOWN])
        if any(o["target"] == LAIR for o in offers):
            break
        w.player["pending"] = None
        sim.step(24)
        band(w)
    assert any(o["target"] == LAIR for o in offers), [o["title"] for o in offers]
    SV.save(w, "1")

    # 渡江: take the job, step outside, ready to march north
    o = next(o for o in offers if o["target"] == LAIR)
    Q.accept(w, o)
    p = w.parties["player"]
    p.inside = None
    p.pos = list(w.terrain.nearest_passable(*w.settlements[TOWN].pos, 3))
    w.player["pending"] = None
    SV.save(w, "2")

    # 剿匪: at the lair, storming it in person
    lair = w.settlements[LAIR]
    p.pos = list(w.terrain.nearest_passable(*lair.pos, 3))
    p.troops = {"zhou_t1": [14, 0], "zhou_inf2": [8, 0], "zhou_inf3": [6, 0], "zhou_arc2": [6, 0]}
    lair.garrison = {"bandit_liukou": [12, 0], "bandit_shan": [5, 0], "bandit_boss": [1, 0]}   # a full lair
    w.hour = w.day * 24 + 10                 # storm it in the morning (the camera needs light)
    w.player["pending"] = {"type": "settlement", "id": LAIR}
    r = P.act(w, "attack_hideout3d", {})
    assert r.get("ok"), r
    setup = w.player["pending"]["setup"]
    setup["battle_size"] = 60
    setup["spawn_gap"] = 40               # start within sight of the lair, so the fight is on camera
    with open(os.path.join(out_dir, "hideout.json"), "w") as f:
        json.dump(setup, f, ensure_ascii=False)
    w.player["pending"] = None

    # 称臣: the lair cleared by the player, renown up, back in 建康 with 卫晞 at home
    q = next(q for q in Q.active(w) if q["target"] == LAIR)
    lair.active = False
    Q._complete(w, q, "")
    w.player["renown"] = 128
    w.heroes[LORD].relations["player"] = 18
    p.troops = {"zhou_t1": [10, 0], "zhou_inf2": [14, 0], "zhou_inf3": [9, 0], "zhou_arc2": [8, 0], "zhou_cav3": [4, 0]}
    lp = w.parties.get(w.heroes[LORD].party)
    if lp:
        lp.inside = TOWN
        lp.pos = list(w.settlements[TOWN].pos)
        lp.target = None
    in_town(w)
    SV.save(w, "3")
    print("prepared: day", w.day, "renown", w.player["renown"])


if __name__ == "__main__":
    main()
