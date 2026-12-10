from __future__ import annotations

from typing import Dict, List

from BaseClasses import ItemClassification, LocationProgressType, Region
from Options import DeathLink, OptionGroup, OptionError

from worlds.AutoWorld import WebWorld, World

from .items import GCFWItem, item_table
from .locations import GCFWLocation, location_table
from .options import (
    GCFWOptions,
    FieldTokenPlacement,
    Goal,
    XpTomeBonus,
    DeathLinkPunishment,
    GemLossPercent,
    WaveSurgeCount,
    WaveSurgeGemLevel,
    SpawnHordeCount,
    SpawnSpecialElements,
    SpawnSpecialCount,
    DeathLinkGracePeriod,
    DeathLinkCooldown,
    AchievementRequiredEffort,
    GrindyAchievements,
    GemPouchGranularity,
    FieldTokenGranularity,
    StashKeyGranularity,
    RandomStartingStages,
    StartingStages,
    W_STARTER_SIDS,
    FieldsRequired,
    Difficulty,
    DisableEndurance,
    DisableTrial,
    StartingOvercrowd,
    StartingWizardLevel,
    EnemyHpMultiplier,
    EnemyArmorMultiplier,
    EnemyShieldMultiplier,
    EnemiesPerWaveMultiplier,
    ExtraWaveCount,
    ExtraShadowCoresPerWave,
)
from .items_skillpoints import (
    fixed_bundle_names,
    sp_slot_data_values,
    SP_SINGLE_NAME,
)
from ._timing import phase, log as _timing_log, report_top_rules
from .rules import set_rules
from .rulesdata import (
    GAME_DATA,
    SKILL_CATEGORIES,
    GEM_POUCH_PLAY_ORDER,
    STAGE_RULES,
)
from .rulesdata_levels import level_requirements as LEVEL_DATA


def _load_game_data():
    return GAME_DATA


def _resolve_fields_required_count(world) -> int:
    """Resolved absolute stage threshold for the active goal.

    Single source of truth so the mod doesn't have to recompute.
    Must match the formulas in rules.py for the corresponding goal.
    """
    goal_value = world.options.goal.value
    if goal_value == 2:
        # fields_count: option already holds the absolute count.
        return int(world.options.fields_required.value)
    return 0


def _load_stages():
    return _load_game_data()["stages"]


def _requirements_contain(reqs: list, target: str) -> bool:
    """Recursively check whether `target` appears as a requirement string
    anywhere in a (possibly nested) requirements list."""
    for r in reqs:
        if isinstance(r, list):
            if _requirements_contain(r, target):
                return True
        elif r == target:
            return True
    return False


def _should_skip_achievement(ach_data: dict, options) -> bool:
    """
    Return True if this achievement should be omitted entirely from AP gen —
    no item in the pool, no location created. The player still earns vanilla
    skill points when triggering it in-game; the mod simply doesn't intercept.

    Triggers:
      - Achievement has `"untrackable": True` (RNG-dependent, hidden mods, etc.).
      - Requires Trial mode (Archipelago has no hooks into Trial mode).
      - Requires Endurance mode AND the player disabled Endurance.
      - Flagged `"grindy": True` AND the grindy_achievements option is off.
    """
    if ach_data.get("untrackable", False):
        return True
    if ach_data.get("grindy", False) and not options.grindy_achievements.value:
        return True
    requirements = ach_data.get("requirements", [])
    # Both Trial and Endurance are unsupported by AP-side gating — the
    # mod is journey-only.  Achievements containing either token are
    # always pruned at gen time so they never appear in the multiworld.
    if _requirements_contain(requirements, "mTrial"):
        return True
    if _requirements_contain(requirements, "mEndurance"):
        return True
    return False


# Module-level cache for stage-stat counter ceilings used by the
# structural-reachability filter.  Populated lazily on first call to
# avoid import-order sensitivity; LEVEL_DATA never changes at runtime,
# so the cache is set-once.
_STAT_COUNTER_CEILINGS: dict | None = None


def _get_stat_counter_ceilings() -> dict:
    """Map of `level_stat_counters` head -> max value any stage carries
    for that head's field(s).  A `<head>:N` requirement is structurally
    unsatisfiable iff N exceeds this ceiling.  Mirrors the qualifying-
    stage selection in rules.py `_compile_req` (level_stat_counters branch)."""
    global _STAT_COUNTER_CEILINGS
    if _STAT_COUNTER_CEILINGS is None:
        from .requirement_tokens import level_stat_counters
        result = {}
        for head, fields in level_stat_counters.items():
            if isinstance(fields, str):
                fields = (fields,)
            result[head] = max(
                (max(d.get(f, 0) for f in fields) for d in LEVEL_DATA.values()),
                default=0,
            )
        _STAT_COUNTER_CEILINGS = result
    return _STAT_COUNTER_CEILINGS


def _stages_for_req(req: str):
    """Mirror rules._compile_req's static_set: return the frozenset of stage
    str_ids that satisfy a per-stage token, or None if the token is global
    (no stage binding). Used by _group_can_be_met to detect AND-groups
    whose per-stage tokens have empty stage-set intersection — those
    compile to _always_false in rules._compile_dnf (lines 1555-1563), so
    the achievement location is permanently unreachable in this seed.
    """
    from .requirement_tokens import (
        item_prefix_map, element_prefix_map, level_stat_counters,
    )
    from .rules import (
        _qualifying_stages_for_element,
        _qualifying_stages_for_stat,
        _element_count_field,
    )

    req = req.strip()

    if req.startswith("Field_"):
        return frozenset({req[len("Field_"):]})

    if req.startswith("Achievement:"):
        return None  # state-dependent ach-reachable closure

    if req in item_prefix_map:
        return None  # item/trait token — global

    def _disjunction_stages(elem_names, count_needed: int):
        union = set()
        for n in elem_names:
            if n == "Wizard Stash":
                return None  # state-dependent stash path
            # _qualifying_stages_for_element takes the PascalCase form
            # ("WizardHunter"), not the display name ("Wizard Hunter").
            # Same conversion rules.py:1229 does inline.
            elem_pascal = _element_count_field(n)[:-len("Count")]
            stages = _qualifying_stages_for_element(elem_pascal, count_needed)
            if stages is None:
                return None  # universally present — no constraint
            union.update(stages)
        return frozenset(union)

    if req in element_prefix_map:
        return _disjunction_stages(element_prefix_map[req], 1)

    # `field:<sid>` binds to that single stage — mirror rules._compile_req's
    # static_set (frozenset({sid})). Checked before the ":" counter branch
    # below, whose int() parse would reject the non-numeric sid.
    if req.startswith("field:"):
        return frozenset({req[len("field:"):].strip()})

    # `r<Creature>` ritual tokens resolve through their `e<Creature>` element
    # set (see rules._compile_req). Apparition carries Ritual-trait broadening
    # that rules._compile_element_or_full reports as a state-dependent (None)
    # static_set, so match that here; the other creatures bind to their
    # pre-placed qualifying stages.
    if req[:1] == "r" and ("e" + req[1:]) in element_prefix_map:
        _elem_names = element_prefix_map["e" + req[1:]]
        if "Apparition" in _elem_names:
            return None
        return _disjunction_stages(_elem_names, 1)

    if ":" in req:
        head, count_str = req.split(":", 1)
        head = head.strip()
        try:
            count_needed = int(count_str.strip())
        except ValueError:
            return None
        if head in element_prefix_map and len(element_prefix_map[head]) > 1:
            return _disjunction_stages(element_prefix_map[head], 1)
        if len(head) >= 2 and head[0] == "e" and head[1].isupper():
            # Canonical PascalCase comes from the display name in
            # element_prefix_map (eAmplifiers → "Amplifier" → "AmplifierCount").
            # Stripping just the "e" leaves the plural for building elements
            # and misses the singular Count field.
            if head in element_prefix_map:
                elem_pascal = _element_count_field(
                    element_prefix_map[head][0]
                )[:-len("Count")]
            else:
                elem_pascal = head[1:]
            stages = _qualifying_stages_for_element(elem_pascal, count_needed)
            if stages is None:
                return None
            return frozenset(stages)
        if head in level_stat_counters:
            return frozenset(_qualifying_stages_for_stat(head, count_needed))

    return None  # everything else is global / has no stage binding


def _can_achievement_be_met(requirements: list) -> bool:
    """
    Check if an achievement can be met based on its requirements (DNF format).
    Returns True if any AND-group can be met, False only if all groups are blocked.

    Three structural blockers are checked from level data:
      * Element presence/count: the achievement names an element (eBeacon,
        eShrine:2, ...) but no stage hosts it at the required count.
        Universal-presence elements (Tower / Wall / Wizard Stash / Marked
        Monster — no Count field anywhere) are never blocked.
      * Stage-stat counter ceiling: the achievement names a counter
        (minWave, minMonsters, markedMonster, ...) at a value no stage
        actually reaches.  Frag Rain (minWave:245 with max WaveCount=100)
        is the canonical case.
      * Same-stage AND-binding: per-stage tokens inside an AND-group must
        all be satisfied on a single stage (rules._compile_dnf intersects
        their static_sets). "Flying Multikill" needs tRitual + 4 monsters
        on one stage; if no such stage exists the access rule compiles to
        _always_false and the location becomes a dead slot for fill.

    Mirrors the runtime check in rules.py `_compile_req` / `_compile_dnf`:
    a `<head>:N` requirement passes iff at least one stage qualifies, AND
    every per-stage token in an AND-group shares at least one stage.
    """
    from .requirement_tokens import element_prefix_map
    from .rules import _element_count_field, _PRESENT_COUNT_FIELDS

    stat_ceilings = _get_stat_counter_ceilings()

    def _element_blocked(elem_name: str, count_needed: int) -> bool:
        """True if this element is structurally unreachable at the required
        count.  Universal-presence elements (no Count field anywhere) are
        never blocked."""
        if elem_name == "Wizard Stash":
            return False  # gated by per-stage keys, not by stage presence
        field = _element_count_field(elem_name)
        if field not in _PRESENT_COUNT_FIELDS:
            return False  # universal / untracked — assume reachable
        return not any(d.get(field, 0) >= count_needed for d in LEVEL_DATA.values())

    def _req_blocked(req: str) -> bool:
        """True if a single requirement string is structurally unsatisfiable
        from level data alone."""
        head = req.split(":", 1)[0].strip()
        count_needed = 1
        if ":" in req:
            try:
                count_needed = int(req.split(":", 1)[1].strip())
            except ValueError:
                count_needed = 1

        # Element / weather / group token (with or without count).
        elem_names = element_prefix_map.get(head)
        if elem_names is not None:
            # Group tokens (eNonMonsters, multi-member) ignore count and
            # pass if any single member is reachable — mirrors rules.py.
            if len(elem_names) > 1:
                return all(_element_blocked(n, 1) for n in elem_names)
            return all(_element_blocked(n, count_needed) for n in elem_names)

        # Stage-stat counter — block iff N exceeds the ceiling.
        if head in stat_ceilings and ":" in req:
            return count_needed > stat_ceilings[head]

        return False  # other tokens (item-pool counters, modes, etc.)

    def _group_can_be_met(group: list) -> bool:
        # Per-token block check (presence/count + counter ceilings).
        for req in group:
            if isinstance(req, list):
                if not _can_achievement_be_met(req):
                    return False
                continue
            if _req_blocked(req.strip()):
                return False
        # Same-stage AND-binding: intersect per-stage tokens' stage-sets.
        # Mirrors rules._compile_dnf:1555-1563 — without this, achievements
        # whose AND-groups need multiple per-stage tokens (eShrine + eWraith
        # + tRitual, etc.) pass the per-token check but compile to
        # _always_false because no single stage hosts every required token
        # together. Dead access rules leave the location unfillable in
        # remaining_fill and cause FillError once junk runs out of homes.
        intersection = None
        for req in group:
            if isinstance(req, list):
                continue
            stages = _stages_for_req(req)
            if stages is None:
                continue
            if intersection is None:
                intersection = set(stages)
            else:
                intersection &= stages
                if not intersection:
                    return False
        return True

    if not requirements:
        return True
    # Normalize to DNF: if first element is a list, treat as OR-of-AND-groups
    if isinstance(requirements[0], list):
        return any(_group_can_be_met(group) for group in requirements)
    return _group_can_be_met(requirements)


def _get_filter_reason(requirements: list) -> str:
    """
    Determine why an achievement was filtered out.
    Returns a string describing the first blocker encountered.
    """
    from .requirement_tokens import element_prefix_map
    from .rules import _element_count_field, _PRESENT_COUNT_FIELDS

    stat_ceilings = _get_stat_counter_ceilings()

    def _flatten(reqs):
        for r in reqs:
            if isinstance(r, list):
                yield from _flatten(r)
            else:
                yield r

    for req in _flatten(requirements):
        req = str(req).strip()
        head = req.split(":", 1)[0].strip()
        count_needed = 1
        if ":" in req:
            try:
                count_needed = int(req.split(":", 1)[1].strip())
            except ValueError:
                count_needed = 1

        # Element / weather / group token.
        elem_names = element_prefix_map.get(head)
        if elem_names is not None:
            for elem_name in elem_names:
                if elem_name == "Wizard Stash":
                    continue
                field = _element_count_field(elem_name)
                if field in _PRESENT_COUNT_FIELDS:
                    if not any(d.get(field, 0) >= count_needed for d in LEVEL_DATA.values()):
                        return f"No stage hosts element '{elem_name}' (need >= {count_needed})"
            continue

        # Stage-stat counter ceiling.
        if head in stat_ceilings and ":" in req:
            ceiling = stat_ceilings[head]
            if count_needed > ceiling:
                return f"No stage has {head} >= {count_needed} (max={ceiling})"
    return "Unknown reason"


class GCFWWebWorld(WebWorld):
    theme = "ocean"

    # YAML template grouping. AP's Options.get_option_groups reads
    # `world.web.option_groups` (i.e. this attribute on the WebWorld), NOT the
    # World class — so it must live here. Each OptionGroup renders as a
    # `#### <name> ####` header block in the generated template; options not
    # listed in any group fall under an auto-generated "Game Options" block.
    option_groups = [
        OptionGroup("Game Options", [
            Goal,
            FieldsRequired,
            RandomStartingStages,
            StartingStages,
            Difficulty,
            AchievementRequiredEffort,
            GrindyAchievements,
            DisableEndurance,
            DisableTrial,
            ExtraShadowCoresPerWave,
        ]),
        OptionGroup("Field Options", [
            FieldTokenGranularity,
            StashKeyGranularity,
            GemPouchGranularity,
            FieldTokenPlacement,
        ]),
        OptionGroup("Difficulty Multipliers", [
            StartingWizardLevel,
            StartingOvercrowd,
            XpTomeBonus,
        ]),
        OptionGroup("Enemy Manipulation Options", [
            EnemyHpMultiplier,
            EnemyArmorMultiplier,
            EnemyShieldMultiplier,
            EnemiesPerWaveMultiplier,
            ExtraWaveCount,
        ]),
        OptionGroup("DeathLink Options", [
            DeathLink,
            DeathLinkPunishment,
            GemLossPercent,
            WaveSurgeCount,
            WaveSurgeGemLevel,
            SpawnHordeCount,
            SpawnSpecialElements,
            SpawnSpecialCount,
            DeathLinkGracePeriod,
            DeathLinkCooldown,
        ]),
    ]


class GemcraftFrostbornWrathWorld(World):
    """GemCraft: Frostborn Wrath is a hex-grid tower defense game with gem crafting.
    Complete stages to receive field tokens that unlock further stages, all shuffled
    into an Archipelago multiworld."""

    game = "GemCraft: Frostborn Wrath"
    web = GCFWWebWorld()
    options_dataclass = GCFWOptions
    options: GCFWOptions
    topology_present = True

    item_name_to_id: Dict[str, int] = {name: data.id for name, data in item_table.items()}
    location_name_to_id: Dict[str, int] = {name: data.id for name, data in location_table.items()}

    def generate_early(self) -> None:
        with phase(f"p{self.player} generate_early"):
            # Universal Tracker re-gen passthrough: when UT triggers a fresh
            # generation via `interpret_slot_data` returning the slot_data
            # dict, that dict lands here under `multiworld.re_gen_passthrough`.
            # Overwrite YAML-rolled option values with the actual seed's
            # resolved values so UT doesn't re-roll randomness (notably
            # `starting_stage`) each reconnect. Every option that influences
            # regions, rules, or item-pool composition is listed — omitting
            # one means UT diverges from the server world along that axis.
            re_gen_passthrough = getattr(self.multiworld, "re_gen_passthrough", {})
            if self.game in re_gen_passthrough:
                slot_data = re_gen_passthrough[self.game]
                for key in (
                    "goal",
                    "difficulty",
                    "fields_required",
                    "field_token_placement",
                    "field_token_granularity",
                    "stash_key_granularity",
                    "gem_pouch_granularity",
                    "achievement_required_effort",
                    "grindy_achievements",
                    "disable_endurance",
                    "disable_trial",
                    "starting_overcrowd",
                    "starting_wizard_level",
                    "xp_tome_bonus",
                ):
                    if key in slot_data:
                        opt = getattr(self.options, key, None)
                        if opt is not None:
                            opt.value = slot_data[key]

            # Resolve the set of starting stages (W tile only). On UT regen,
            # reuse the resolved set shipped in slot_data so we never re-roll.
            _pt = re_gen_passthrough.get(self.game) if self.game in re_gen_passthrough else None
            if _pt is not None and "starting_stages" in _pt:
                self.start_sids = set(_pt["starting_stages"])
            else:
                rand_n = self.options.random_starting_stages.value
                if rand_n == 0:
                    chosen = set(self.options.starting_stages.value)
                    if not chosen:
                        raise OptionError(
                            f"[{self.player_name}] 'starting_stages' must list at "
                            f"least one W field when 'random_starting_stages' is 0."
                        )
                    self.start_sids = chosen
                else:
                    self.start_sids = set(self.random.sample(W_STARTER_SIDS, rand_n))
            self.start_sid = sorted(self.start_sids)[0]

            # Hard and Extreme lean on Endurance runs for the extra XP needed to
            # reach the (difficulty-flat) WL gates — their clears grant so little
            # XP that Journey alone can't keep pace, so Endurance is the catch-up
            # path if a player gets stuck. Refuse to generate a Hard/Extreme seed
            # with Endurance disabled: fail loudly so the player fixes the YAML
            # rather than shipping an over-tight / potentially unwinnable seed.
            if (self.options.difficulty.value in (Difficulty.option_hard,
                                                  Difficulty.option_extreme)
                    and self.options.disable_endurance.value):
                raise OptionError(
                    f"[{self.player_name}] Hard and Extreme difficulty require "
                    f"Endurance mode (the catch-up XP path if you get stuck): set "
                    f"'disable_endurance' to false (Endurance ON), or choose a "
                    f"lower difficulty."
                )

            # Under Universal Tracker the multiworld is regenerated as a single
            # player (just the tracked slot), so `players == 1` even for a real
            # multiplayer seed. Skip the player-count guards in that case, or UT
            # crashes on a 'different_world'/'own_world' slot when it regenerates
            # with a single yaml.
            #
            # Both signals are valid here: `generation_is_fake` is set
            # unconditionally by UT on the regenerated multiworld, and our
            # `interpret_slot_data` hook means `re_gen_passthrough` is populated
            # too. We check both for robustness across UT versions.
            generation_for_UT = (
                getattr(self.multiworld, "generation_is_fake", False)
                or self.game in re_gen_passthrough
            )

            if (not generation_for_UT
                    and self.options.field_token_placement.value == FieldTokenPlacement.option_different_world
                    and self.multiworld.players == 1):
                raise Exception(f"{self.player_name}: field_token_placement 'different_world' requires more than one player.")
            if (not generation_for_UT
                    and self.options.field_token_placement.value == FieldTokenPlacement.option_own_world
                    and self.multiworld.players == 1):
                raise Exception(f"{self.player_name}: field_token_placement 'own_world' requires more than one player.")

            # own_world / different_world = AP's native local_items / non_local_items for this slot's Field Tokens.
            # Main applies them as locality item rules after set_rules, and the main fill places the tokens WITH
            # swapping. (Replaces pre_fill's locked all-state fill_restrictive for own_world and the hand-rolled
            # item_rule for different_world: the locked pre-fill dead-ended ~3% of own_world/different_world
            # multiworlds.) Main clears both sets when players == 1, so UT regen of a single slot is unaffected.
            placement = self.options.field_token_placement.value
            if placement != FieldTokenPlacement.option_any_world:
                from . import gating as _gating
                token_names = set(_gating.field_tokens_for_pool(
                    self.options.field_token_granularity.value, self.start_sids))
                if placement == FieldTokenPlacement.option_own_world:
                    self.options.local_items.value |= token_names
                else:
                    self.options.non_local_items.value |= token_names

            # Progression talisman: deterministically build the 25-fragment set
            # for this seed. Seed a DEDICATED RNG from a single world.random draw
            # so the (thousands of) search rolls don't perturb the rest of
            # generation, while staying reproducible (UT regen draws the same
            # value). Stored on self for both slot_data and later logic use.
            import random as _random
            from .talisman_gen import generate_progression_set
            self.talisman_set = generate_progression_set(
                _random.Random(self.random.getrandbits(64)))

    _JOURNEY_PRIORITY_FRACTION = 0.75
    _PRIORITY_PROGRESSION_CAP = 0.5

    # Per-player monotonic version counter, bumped whenever this player's
    # progression items change. rules._gcfw_state_sig reads it as an O(1)
    # cache-validity key instead of recomputing sum(prog_items.values())
    # (O(#items)) on every one of the ~20M cache accesses during fill.
    # Falls back to the content signature if a state never went through here
    # (e.g. a bare copy), so correctness never depends on the stamp existing.
    def collect(self, state, item) -> bool:
        change = super().collect(state, item)
        if change:
            ver = getattr(state, "_gcfw_ver", None)
            if ver is None:
                ver = state._gcfw_ver = {}
            ver[self.player] = ver.get(self.player, 0) + 1
            self._wl_base_delta(state, item, +1)
            self._beaten_delta(state, item, +1)
        return change

    def remove(self, state, item) -> bool:
        change = super().remove(state, item)
        if change:
            ver = getattr(state, "_gcfw_ver", None)
            if ver is None:
                ver = state._gcfw_ver = {}
            ver[self.player] = ver.get(self.player, 0) + 1
            self._wl_base_delta(state, item, -1)
            self._beaten_delta(state, item, -1)
        return change

    # Running wizard-level base maintained incrementally so rules._wl_of is O(1)
    # instead of re-summing 122 "<sid> Cleared" markers on every WL gate check.
    # `_wl_xp_by_item` (name -> eff_xp) is published on the world in
    # rules.set_rules; before that (e.g. precollect in __init__) it's absent and
    # this is a no-op — no Cleared events are precollected, so the base stays 0.
    # Only the 0<->1 count transition moves the base, matching _wl_of's binary
    # `state.has` semantics. On first touch of an untracked state (a bare
    # copy that never went through here) the base is recomputed from prog_items
    # (which already reflects this collect/remove), so no delta is applied.
    def _wl_base_delta(self, state, item, sign: int) -> None:
        xp_map = getattr(self, "_wl_xp_by_item", None)
        if xp_map is None:
            return
        xp = xp_map.get(item.name)
        if not xp:
            return
        p = self.player
        count = state.prog_items[p].get(item.name, 0)
        if not ((sign > 0 and count == 1) or (sign < 0 and count == 0)):
            return  # not a 0<->1 transition; base unchanged
        base_map = getattr(state, "_gcfw_wl_base", None)
        if base_map is None:
            base_map = state._gcfw_wl_base = {}
        if p in base_map:
            base_map[p] += sign * xp
        else:
            base_map[p] = sum(x for n, x in self._wl_xp_items
                              if state.prog_items[p].get(n, 0) > 0)

    # Running fields-beaten count (held "<sid> Cleared" markers) so
    # rules._fields_beaten is O(1) for `fieldsBeaten:N`. `_beaten_marker_names`
    # is published on the world in rules.set_rules; before that it's absent and
    # this is a no-op. Same 0<->1 transition and bare-copy recount semantics as
    # _wl_base_delta.
    def _beaten_delta(self, state, item, sign: int) -> None:
        names = getattr(self, "_beaten_marker_names", None)
        if names is None or item.name not in names:
            return
        p = self.player
        count = state.prog_items[p].get(item.name, 0)
        if not ((sign > 0 and count == 1) or (sign < 0 and count == 0)):
            return  # not a 0<->1 transition; count unchanged
        beaten_map = getattr(state, "_gcfw_fields_beaten", None)
        if beaten_map is None:
            beaten_map = state._gcfw_fields_beaten = {}
        if p in beaten_map:
            beaten_map[p] += sign
        else:
            beaten_map[p] = sum(1 for n in names if state.prog_items[p].get(n, 0) > 0)

    def pre_fill(self) -> None:
        with phase(f"p{self.player} pre_fill"):
            # Bias 75% of Journey checks to hold progression items via main fill.
            # priority_locations is multiworld-safe — items can come from any
            # player's pool; only the destination is preferred.
            # Capped at half this player's own progression count: AP's priority
            # fill places progression WITHOUT swapping, and with no deprioritized
            # progression to fall back on it raises FillError when the last items
            # only fit priority spots that need them. Coarse pools (per-tile
            # tokens, stash keys off: ~89 progression vs 91 priority spots) hit
            # that ~15% of the time.
            # Skipped entirely with achievements off: Journeys are already half of
            # the 244 checks, so the bias adds little and was the main cause of
            # FillErrors there (e.g. per_stage tokens + per_tile keys: 0/20 seeds
            # filled with the bias, 18/20 without).
            journey_locs = [
                loc for loc in self.multiworld.get_locations(self.player)
                if loc.name.endswith(" - Journey")
            ] if self.options.achievement_required_effort.value else []
            own_progression = sum(1 for item in self.multiworld.itempool
                                  if item.player == self.player and item.advancement)
            if journey_locs:
                self.multiworld.random.shuffle(journey_locs)
                sample_size = max(1, min(int(len(journey_locs) * self._JOURNEY_PRIORITY_FRACTION),
                                         int(own_progression * self._PRIORITY_PROGRESSION_CAP)))
                for loc in journey_locs[:sample_size]:
                    loc.progress_type = LocationProgressType.PRIORITY

            # Grindy achievements (only locations when grindy_achievements is
            # on) are EXCLUDED: they only ever hold filler, so hours of farming
            # never gate anyone's progression.
            if self.options.grindy_achievements.value:
                from .rulesdata_achievements import achievement_requirements as _all_ach
                for loc in self.multiworld.get_locations(self.player):
                    if not loc.name.startswith("Achievement: "):
                        continue
                    if _all_ach.get(loc.name[len("Achievement: "):], {}).get("grindy", False):
                        loc.progress_type = LocationProgressType.EXCLUDED

            # field_token_placement own_world / different_world is handled in generate_early via local_items /
            # non_local_items (core locality rules), not here.

    def create_item(self, name: str) -> GCFWItem:
        data = item_table[name]
        return GCFWItem(name, data.classification, data.id, self.player)

    def _trim_pool_to_fit(self, pool: List[GCFWItem], total_locations: int) -> List[GCFWItem]:
        """The pool has more items than this slot has locations (only possible with achievements off and fine granularity). Drop non-progression items to fit — lowest-value XP tomes first, then Shadow Core stashes — and fail loudly if progression alone still doesn't fit."""
        progression = sum(1 for item in pool if item.advancement)
        if progression > total_locations:
            raise OptionError(
                f"[{self.player_name}] Item pool needs {progression} progression items but only "
                f"{total_locations} locations exist. Coarsen field_token_granularity / "
                f"stash_key_granularity / gem_pouch_granularity, or raise achievement_required_effort.")
        drop_order = ("Tattered Scroll", "Worn Tome", "Ancient Grimoire")

        def drop_rank(item: GCFWItem):
            if item.advancement:
                return None
            for rank, prefix in enumerate(drop_order):
                if item.name.startswith(prefix):
                    return rank, -int(item.name.rsplit("#", 1)[-1])
            return len(drop_order), item.name  # Shadow Cores (useful) last

        candidates = sorted((item for item in pool if drop_rank(item) is not None), key=drop_rank)
        drop = set(id(item) for item in candidates[:len(pool) - total_locations])
        return [item for item in pool if id(item) not in drop]

    def create_items(self) -> None:
        import time as _t; _t0 = _t.perf_counter()
        stages = _load_stages()
        pool: List[GCFWItem] = []

        # Field tokens — count and names depend on field_token_granularity:
        #   per_stage: 122 tokens (one per stage), starter's token precollected
        #   per_tile:  26 tokens (one per stage prefix), starter's tile precollected
        # The starter's covering token is always pushed to precollected items
        # so Menu->starter is satisfied without the player having to find it.
        from . import gating as _gating
        ft_gran = self.options.field_token_granularity.value
        # Progressive variants need M copies precollected (M = starter's index
        # in the unlock order + 1) so the starter is reachable from frame 0.
        # Distinct variants precollect a single covering item.
        for tok_name in _gating.starter_field_tokens_to_precollect(self.start_sids, ft_gran):
            self.multiworld.push_precollected(self.create_item(tok_name))
        for token_name in _gating.field_tokens_for_pool(ft_gran, self.start_sids):
            pool.append(self.create_item(token_name))

        # Skills (includes gem-type unlocks at positions 7–12)
        for name in item_table:
            if name.endswith(" Skill"):
                pool.append(self.create_item(name))

        # Battle traits — one copy per player. Each GCFW player needs 15 traits
        # in their own pool; AP routes ownership and cross-player drops automatically.
        # When `starting_overcrowd` is on, Overcrowd is precollected (removed from
        # this player's pool) and an Extra XP Item is added in its place to keep
        # the item count == location count.
        battle_trait_items = [name for name in item_table if name.endswith(" Battle Trait")]
        for name in battle_trait_items:
            if name == "Overcrowd Battle Trait" and self.options.starting_overcrowd:
                self.multiworld.push_precollected(self.create_item(name))
                pool.append(self.create_item("Extra XP Item #1"))
            else:
                pool.append(self.create_item(name))

        # Talisman fragments: ONLY the 25 AP "perfect placement" fragments are
        # AP items now (received from AP, bought in the AP Shop). The other ~28
        # specific fragments — and the retired "extra" fragments (1200–1246) —
        # are no longer placed; those talismans are collected through normal
        # gameplay (wave drops / wizard stashes).
        # Shadow core stashes: only the base per-field stashes (17) stay AP; the
        # "extra" stashes (1300+) were retired. Both freed sets become filler
        # via the SP-bundle fill below.
        from .talismans import PROGRESSION_ALL_TALISMAN_NAMES
        for name in item_table:
            if name.endswith(" Talisman Fragment") and name != "Talisman Fragment":
                if name in PROGRESSION_ALL_TALISMAN_NAMES:
                    pool.append(self.create_item(name))
            elif name.endswith(" Shadow Cores"):
                pool.append(self.create_item(name))

        # XP tomes — fixed counts scaled so option=50→50 levels, option=300→300 levels.
        # 32 Tattered + 6 Worn + 2 Ancient = 40 tomes; at multiplier 1 (option=50): 32+12+6=50.
        for name, count in (("Ancient Grimoire", 2), ("Worn Tome", 6), ("Tattered Scroll", 32)):
            for i in range(count):
                pool.append(self.create_item(f"{name} #{i+1}"))

        # Achievements — locations only (no longer 1:1 items). SP is filler now,
        # so achievement *locations* still get checks but the items at those
        # locations come from the general pool. Still need to mutate
        # achievement requirements here because rules.py reads them at set_rules time.
        required_effort = self.options.achievement_required_effort.value
        if required_effort > 0:
            from .rulesdata_achievements import achievement_requirements as all_achievements

            def _reqs_have_trait(reqs):
                for r in reqs:
                    if isinstance(r, list):
                        if _reqs_have_trait(r):
                            return True
                    elif "trait" in r.lower():
                        return True
                return False

            def _strip_elements(reqs):
                result = []
                for r in reqs:
                    if isinstance(r, list):
                        inner = _strip_elements(r)
                        if inner:
                            result.append(inner)
                    else:
                        r_lower = r.lower()
                        # Keep loadout tokens (trait / skill), Achievement:
                        # chain tokens, AND the fieldsBeaten:N progress floor.
                        # fieldsBeaten is NOT an element / stage-reach
                        # requirement, and every requirement set must keep
                        # exactly one (rules._check_fields_beaten_tokens).
                        if ("trait" in r_lower or "skill" in r_lower
                                or r.startswith("Achievement:")
                                or r_lower.startswith("fieldsbeaten")):
                            result.append(r)
                return result

            # Simplify achievements: if they have trait requirements, remove element requirements
            # This avoids circular dependencies where trait items might be in trait-locked locations
            for ach_name, ach_data in all_achievements.items():
                requirements = ach_data.get("requirements", [])
                if requirements and _reqs_have_trait(requirements):
                    ach_data["requirements"] = _strip_elements(requirements)

            # Track which achievements get an actual AP location for the chain
            # injection step. Mirror the filters create_regions uses so the two
            # stay in sync.
            included_achievements = set()
            effort_hierarchy = ["Trivial", "Minor", "Major", "Extreme"]
            max_effort_str = effort_hierarchy[min(required_effort - 1, len(effort_hierarchy) - 1)]
            for ach_name, ach_data in all_achievements.items():
                ach_effort = ach_data.get("required_effort", "Trivial")
                if ach_effort in effort_hierarchy:
                    if effort_hierarchy.index(ach_effort) > effort_hierarchy.index(max_effort_str):
                        continue
                if _should_skip_achievement(ach_data, self.options):
                    continue
                if not _can_achievement_be_met(ach_data.get("requirements", [])):
                    continue
                included_achievements.add(ach_name)

        # Wizard Stash keys — count and names depend on stash_key_granularity:
        #   per_stage: 122 keys (one per stage)
        #   per_tile:  26 keys (one per stage prefix)
        #   global:    1 master key
        from . import gating as _gating
        for key_name in _gating.stash_keys_for_pool(self.options.stash_key_granularity.value):
            pool.append(self.create_item(key_name))

        # Gempouches — added based on gem_pouch_granularity option.
        # No pouch is precollected: the starter stage (whichever prefix the
        # seed picks) is bootstrappable via Hollow Gems supplied by the mod's
        # HollowGemInjector when the matching pouch is missing. So every
        # pouch goes into the pool and gets randomized.
        for pouch_name in _gating.pouches_for_pool(self.options.gem_pouch_granularity.value):
            pool.append(self.create_item(pouch_name))

        # SP filler — fills all remaining unfilled location slots with
        # fixed-value skillpoint items. First the 40 always-present bundles
        # (32 Small @5 + 6 Medium @25 + 2 Big @250 = 810 SP), then single
        # "Skillpoint" items (1 SP each) to soak up whatever slots remain.
        # Values are constant; the total SP a seed grants scales purely with
        # its check count (more achievements -> more singles), mirroring vanilla
        # "do more, get more". Values ship via slot_data (sp_bundle_values) so
        # the mod grants the same amounts and counts them for skillPoints:N.
        # Count only REAL (addressed) locations — Journey / Wizard stash /
        # achievements. Event locations (Victory, goal victories, and the
        # per-stage "Clear <sid>" XP events) have address=None and are filled by
        # place_locked_item in generate_basic, so they must NOT inflate the pool.
        total_locations = sum(1 for region in self.multiworld.regions
                              if region.player == self.player
                              for loc in region.locations
                              if loc.address is not None)
        self.sp_bundle_values: List[int] = sp_slot_data_values()
        remaining = total_locations - len(pool)
        if remaining < 0:
            pool = self._trim_pool_to_fit(pool, total_locations)
            remaining = 0
        if remaining > 0:
            bundles = fixed_bundle_names()
            # If there aren't even enough filler slots for all 40 fixed bundles
            # (only possible with very few locations + very coarse item
            # granularity), shuffle and take what fits so we never overflow the
            # location count.
            if len(bundles) > remaining:
                self.random.shuffle(bundles)
                bundles = bundles[:remaining]
            for name in bundles:
                pool.append(self.create_item(name))
            for _ in range(remaining - len(bundles)):
                pool.append(self.create_item(SP_SINGLE_NAME))

        self.multiworld.itempool += pool
        _timing_log(f"p{self.player} create_items: {(_t.perf_counter()-_t0)*1000:.1f} ms (pool={len(pool)})")

    def create_regions(self) -> None:
        import time as _t; _t0 = _t.perf_counter()
        # start_sids / start_sid (primary) resolved in generate_early(). The
        # starters' baked `requirements` in rulesdata_levels.py are intentionally
        # ignored at rule-time (see rules.set_rules); Menu connects to the
        # primary starter and the rest of the set is free via precollected tokens.

        stages = _load_stages()
        # All stages get a region (needed for the region graph).
        # W1 has no AP item/locations but is the world entry point.
        all_stage_map = {s["str_id"]: s for s in stages}

        menu_region = Region("Menu", self.player, self.multiworld)
        self.multiworld.regions.append(menu_region)

        # Create one region per stage — every stage has AP locations (Journey + Wizard stash).
        # All locations are normal progress type; XP and token gates are on region connections.
        # Wizard stash is additionally gated behind a per-stage "Wizard Stash {str_id} Unlock" item
        # (see _gate_wizard_stash_locations in rules.py).
        stage_regions: Dict[str, Region] = {}
        for str_id, stage in all_stage_map.items():
            region = Region(str_id, self.player, self.multiworld)
            journey_name = f"Complete {str_id} - Journey"
            journey_data = location_table[journey_name]
            region.locations.append(GCFWLocation(self.player, journey_name, journey_data.id, region))
            wiz_loc_name = f"Complete {str_id} - Wizard stash"
            wiz_loc_data = location_table[wiz_loc_name]
            region.locations.append(GCFWLocation(self.player, wiz_loc_name, wiz_loc_data.id, region))
            # WL-gating: a "Clear <sid>" event (no AP address) holds the
            # "<sid> Cleared" XP marker, driving the wizard-level progression.
            region.locations.append(GCFWLocation(self.player, f"Clear {str_id}", None, region))
            stage_regions[str_id] = region
            self.multiworld.regions.append(region)

        # Create achievements region with locations based on required_effort
        required_effort = self.options.achievement_required_effort.value
        if required_effort > 0:
            from .rulesdata_achievements import achievement_requirements as all_achievements

            achievements_region = Region("Achievements", self.player, self.multiworld)

            # Effort hierarchy for filtering
            effort_hierarchy = ["Trivial", "Minor", "Major", "Extreme"]
            max_effort_str = effort_hierarchy[min(required_effort - 1, len(effort_hierarchy) - 1)] if required_effort > 0 else "Trivial"

            # Add achievement locations filtered by required_effort level
            for ach_name, ach_data in all_achievements.items():
                # Filter by required_effort level
                ach_effort = ach_data.get("required_effort", "Trivial")
                if ach_effort in effort_hierarchy:
                    if effort_hierarchy.index(ach_effort) > effort_hierarchy.index(max_effort_str):
                        continue  # Skip achievements above selected effort level

                # Untrackable / Trial / disabled-Endurance — no AP location.
                if _should_skip_achievement(ach_data, self.options):
                    continue

                requirements = ach_data.get("requirements", [])
                if not _can_achievement_be_met(requirements):
                    continue  # Skip achievements with truly unavailable requirements

                loc_name = f"Achievement: {ach_name}"
                if loc_name in location_table:
                    loc_data = location_table[loc_name]
                    loc = GCFWLocation(self.player, loc_name, loc_data.id, achievements_region)
                    achievements_region.locations.append(loc)

            self.multiworld.regions.append(achievements_region)
            menu_region.connect(achievements_region, "Achievements")

        if self.options.goal.value == 0:
            kill_gatekeeper_region = Region("Kill Gatekeeper Goal", self.player, self.multiworld)
            kill_gatekeeper_region.locations.append(GCFWLocation(self.player, "Complete A4 - Frostborn Wrath Victory", None, kill_gatekeeper_region))
            self.multiworld.regions.append(kill_gatekeeper_region)
            menu_region.connect(kill_gatekeeper_region, "Kill Gatekeeper")

        if self.options.goal.value == 1:
            kill_swarm_queen_region = Region("Kill Swarm Queen Goal", self.player, self.multiworld)
            kill_swarm_queen_region.locations.append(GCFWLocation(self.player, "Kill Swarm Queen Victory", None, kill_swarm_queen_region))
            self.multiworld.regions.append(kill_swarm_queen_region)
            menu_region.connect(kill_swarm_queen_region, "Kill swarm")

        # fields_count goal: victory in a dedicated region
        if self.options.goal.value == 2:
            fields_count_region = Region("Fields Count Goal", self.player, self.multiworld)
            fields_count_region.locations.append(GCFWLocation(self.player, "Fields Count Victory", None, fields_count_region))
            self.multiworld.regions.append(fields_count_region)
            menu_region.connect(fields_count_region, "Fields Count")

        # Connect Menu → starting stage. All other stages connect from the
        # starting stage in set_rules.
        menu_region.connect(stage_regions[self.start_sid], "Start")
        _timing_log(f"p{self.player} create_regions: {(_t.perf_counter()-_t0)*1000:.1f} ms")

    def set_rules(self) -> None:
        with phase(f"p{self.player} set_rules"):
            set_rules(self)

    def generate_basic(self) -> None:
        import time as _t; _t0 = _t.perf_counter()
        # Place the Victory event at the goal-appropriate location.
        if self.options.goal.value == 1:
            victory_name = "Kill Swarm Queen Victory"
        elif self.options.goal.value == 2:
            victory_name = "Fields Count Victory"
        else:
            victory_name = "Complete A4 - Frostborn Wrath Victory"
        victory_loc = self.multiworld.get_location(victory_name, self.player)
        victory_loc.place_locked_item(
            GCFWItem("Victory", ItemClassification.progression, None, self.player)
        )

        # Place each stage's "<sid> Cleared" marker (locked) on its "Clear <sid>"
        # event location. The markers drive the vanilla parent gate (fields) and
        # the derived WL (achievement floors). Named as a location:item pair so
        # the spoiler reads "Clear S1: S1 Cleared".
        from .vanilla_tree import VANILLA_DEPTH as _ALL_SIDS
        for sid in _ALL_SIDS:
            try:
                loc = self.multiworld.get_location(f"Clear {sid}", self.player)
            except KeyError:
                continue
            loc.place_locked_item(
                GCFWItem(f"{sid} Cleared", ItemClassification.progression, None, self.player)
            )

        # Skills stay in the shared item pool — placed anywhere by Archipelago's fill algorithm.
        _timing_log(f"p{self.player} generate_basic: {(_t.perf_counter()-_t0)*1000:.1f} ms")


    @staticmethod
    def interpret_slot_data(slot_data: dict) -> dict:
        """Universal Tracker hook. Returning a non-None value tells UT to
        restart generation with the returned dict accessible via
        `multiworld.re_gen_passthrough[self.game]`. generate_early picks the
        resolved option values up from there so UT does NOT re-roll YAML
        randomness (notably `starting_stage`) on every reconnect."""
        return slot_data


    def fill_slot_data(self) -> Dict:
        # Main fill happens between generate_basic and fill_slot_data, so this
        # is where we dump the per-rule call counters.
        report_top_rules()
        from ._timing import report_counters as _report_counters
        _report_counters()
        import time as _t; _t0 = _t.perf_counter()
        gd = _load_game_data()
        stages = gd["stages"]

        # Field token map: item AP ID (str) → stage str_id
        token_map = {
            str(s["item_ap_id"]): s["str_id"]
            for s in stages
            if s["item_ap_id"] is not None
        }

        # Stages that are immediately playable from session start. The exact
        # set depends on granularity AND whether progressive: distinct modes
        # cover the starter's tile/stage; progressive modes cover the
        # first M groups of the unlock order, where M = starter's position + 1
        # (i.e. the same M copies the apworld precollects). The mod uses this
        # list for HollowGemInjector, FirstPlayBypass, and free-buildings.
        #
        # NOTE: doing this via item-name equality breaks under progressive,
        # since every stage shares the same singleton item name. The helper
        # uses the same M-position logic that drives precollect.
        from . import gating as _gating
        ft_gran = self.options.field_token_granularity.value
        free_stages = _gating.free_stages_for_starter(self.start_sids, ft_gran)

        # Talisman map: item AP ID (str) → "seed/rarity/type/upgradeLevel" (IDs 900–952)
        # Only the 25 AP "perfect placement" fragments are AP items now, so the
        # maps ship just those (the extras 1200–1246 were retired, and the other
        # ~28 specific fragments are normal gameplay loot). Keeps the mod's
        # toasts / name lookups / debug grant menu limited to real AP items.
        from .talismans import PROGRESSION_ALL_TALISMAN_NAMES
        talisman_map = {
            str(frag["item_ap_id"]): frag["tal_data"]
            for frag in gd["talisman_fragments"]
            if f"{frag['str_id']} Talisman Fragment" in PROGRESSION_ALL_TALISMAN_NAMES
        }

        # Talisman name map: item AP ID (str) → display name (the 25 AP fragments)
        talisman_name_map = {
            str(frag["item_ap_id"]): f"{frag['str_id']} Talisman Fragment"
            for frag in gd["talisman_fragments"]
            if f"{frag['str_id']} Talisman Fragment" in PROGRESSION_ALL_TALISMAN_NAMES
        }

        # Wiz stash talisman data: str_id → "seed/rarity/type/upgradeLevel"
        # Used by NormalProgressionBlocker to identify and remove stash-granted fragments.
        wiz_stash_tal_data = {
            frag["str_id"]: frag["tal_data"]
            for frag in gd["talisman_fragments"]
        }

        # Talisman charge map: property_id (str) → { fragment AP id (str) → value
        # at max upgrade }. Only the six Max-*-Charge properties (21–26) are
        # shipped — they're what the `tm<Spell>Charge:N` achievement tokens gate
        # on. Lets the mod's LogicEvaluator sum a held fragment set's charge
        # contribution the same way the apworld's `_sum_talisman_property` does
        # (rules.py), so the tracker's in-logic dots match generation.
        # Built over ALL progression fragments (unfiltered), exactly mirroring
        # rules._TALISMAN_PROPERTY_CONTRIBUTIONS / _sum_talisman_property; the
        # mod's hasItem() guard naturally ignores any fragment not actually in
        # the item pool, so the sums stay identical to the apworld gate.
        from .rulesdata_talisman import progression_talismans as _prog_tal
        _CHARGE_PROP_IDS = (21, 22, 23, 24, 25, 26)
        talisman_charge_map = {}
        for _frag_name, _frag in _prog_tal.items():
            _frag_apid = _frag.get("ap_id")
            if _frag_apid is None:
                continue
            for _pid, _pval in _frag.get("properties_at_max", []):
                if _pid in _CHARGE_PROP_IDS and _pval > 0:
                    talisman_charge_map.setdefault(str(_pid), {})[str(_frag_apid)] = _pval

        # Static talisman: pair each of the 25 PROGRESSION fragment ITEMS to one
        # synthetic slot. The synthetic set (self.talisman_set) is a legal tiling
        # (talisman_gen.py); when the player FINDS the fragment item mapped to a
        # slot, the mod unlocks that slot and sockets the synthetic fragment for
        # it (the item is the trigger; the socketed fragment is the synthetic
        # one so the grid always tiles). We tag each set entry with `ap_id` here.
        from .talismans import (
            MATCHING_TALISMAN_NAMES,
            PROGRESSION_CORNER_TALISMAN_NAMES,
            PROGRESSION_EDGE_TALISMAN_NAMES,
        )
        _prog_frag_names = (MATCHING_TALISMAN_NAMES
                            | PROGRESSION_CORNER_TALISMAN_NAMES
                            | PROGRESSION_EDGE_TALISMAN_NAMES)
        _prog_frag_apids = sorted(
            frag["item_ap_id"] for frag in gd["talisman_fragments"]
            if f"{frag['str_id']} Talisman Fragment" in _prog_frag_names
        )
        _tal_set_sorted = sorted(getattr(self, "talisman_set", []),
                                 key=lambda e: e["slot"])
        if len(_prog_frag_apids) != len(_tal_set_sorted):
            _timing_log(f"p{self.player} WARN talisman pairing mismatch: "
                        f"{len(_prog_frag_apids)} items vs {len(_tal_set_sorted)} slots")
        for _apid, _entry in zip(_prog_frag_apids, _tal_set_sorted):
            _entry["ap_id"] = _apid

        # Shadow core map: item AP ID (str) → amount (IDs 1000–1016). Only the
        # base per-field stashes stay AP items; the extra stashes (1300+) were
        # retired.
        shadow_core_map = {
            str(sc["item_ap_id"]): sc["total"]
            for sc in gd["shadow_core_stashes"]
        }

        # Shadow core name map: item AP ID (str) → display name (IDs 1000–1016)
        shadow_core_name_map = {
            str(sc["item_ap_id"]): f"{sc['str_id']} Shadow Cores"
            for sc in gd["shadow_core_stashes"]
        }

        # XP tome levels — 32 Tattered + 6 Worn + 2 Ancient = 40 tomes.
        # At multiplier 1 (option=50): 32×1 + 6×2 + 2×3 = 50 levels exactly.
        # At multiplier 6 (option=300): 32×6 + 6×12 + 2×18 = 300 levels exactly.
        xp_target = self.options.xp_tome_bonus.value
        multiplier = xp_target / 50.0
        tattered_levels = max(1, round(multiplier))
        worn_levels     = max(1, round(multiplier * 2))
        ancient_levels  = max(1, round(multiplier * 3))

        # --- In-game tracker: per-achievement requirements map ---
        # Stage logic (WIZLOCK skills + prereq tokens + talisman counters)
        # is shipped via logic.json (generate_ap_data.py); slot_data here
        # only carries options + the per-achievement requirements list so the
        # mod's AchievementLogicEvaluator can mirror the in-logic display.
        # Mirror exactly the same effort / skip / structural-reachability
        # filters that create_regions applies when generating AP locations,
        # so the mod's AchievementLogicEvaluator tracks the same set as
        # Universal Tracker. Without these filters the mod shows
        # achievements that don't exist as AP locations (e.g. untrackable,
        # Trial-only, or structurally-impossible achievements), which
        # makes its "in-logic count" diverge from UT's.
        achievement_requirements_map: Dict[str, list] = {}
        required_effort = self.options.achievement_required_effort.value
        if required_effort > 0:
            from .rulesdata_achievements import achievement_requirements as all_achievements

            effort_hierarchy = ["Trivial", "Minor", "Major", "Extreme"]
            max_effort_idx = min(required_effort - 1, len(effort_hierarchy) - 1)

            for ach_name, ach_data in all_achievements.items():
                ach_effort = ach_data.get("required_effort", "Trivial")
                if ach_effort in effort_hierarchy:
                    if effort_hierarchy.index(ach_effort) > max_effort_idx:
                        continue
                if _should_skip_achievement(ach_data, self.options):
                    continue
                requirements = ach_data.get("requirements", [])
                if not requirements:
                    continue
                if not _can_achievement_be_met(requirements):
                    continue
                achievement_requirements_map[ach_name] = requirements

        # --- Field / achievement gating data for the mod tracker ---
        # Fields: a field is in logic once its vanilla parent is in logic
        # (clearable), mirroring the apworld's "<parent> Cleared" gate:
        #   field_parents:      {str_id: vanilla parent str_id}; the starter
        #                       group and the root are omitted (see set_rules).
        # Achievement floors are `fieldsBeaten:N` tokens inside the requirements
        # (shipped via achievement_logic.json), so no achievement WL ships here.
        # The derived-WL inputs below stay until the WL cleanup (step 08):
        #   wl_eff_xp:          {str_id: per-field XP for THIS difficulty} — the
        #                       mod sums these over cleared fields for derived WL.
        #   xp_trait_ap_ids:    AP item ids of the 4 XP-scaling traits; the mod
        #                       counts how many are held to pick the multiplier.
        #   xp_trait_multiplier:[1.0,1.2,1.44,1.728,2.0736] — index = count held.
        #   xp_trait_min_wl:    [0,10,20,30,40] — harness gate; the k-th trait only
        #                       counts once WL-with-(k-1)-traits >= this[k].
        # See difficulty_gates.py for the canonical formula + wl_test_vectors.json
        # (the parity contract the mod's ported level_from_xp must reproduce).
        from .difficulty_gates import (
            EFF_XP as _DG_EFF, DIFFICULTIES as _DG_DIFFS,
            XP_TRAIT_ITEM_NAMES as _DG_XPT, XP_TRAIT_MULTIPLIER as _DG_XPM,
            XP_TRAIT_MIN_WL as _DG_XPMINWL,
        )
        # The starter GROUP — the start stage plus its immediately-playable
        # tile mates (free_stages, tokens precollected) — is always reachable,
        # so it has no parent entry. set_rules publishes the same exempted map.
        field_parents = dict(getattr(self, "field_parents", {}))
        for _fsid in free_stages:
            field_parents.pop(_fsid, None)
        # Per-stage fields-beaten floor (rulesdata_settings.tile_fields_beaten,
        # starter group exempt, capped), resolved in set_rules: {str_id: N>0}.
        # The mod gates BEAT (in logic) and ENGAGE on it; ENTER is not gated.
        field_beaten_floors = dict(getattr(self, "field_beaten_floors", {}))
        for _fsid in free_stages:
            field_beaten_floors.pop(_fsid, None)
        _wl_diff_name = _DG_DIFFS[self.options.difficulty.value]
        wl_eff_xp = {sid: int(x) for sid, x in _DG_EFF[_wl_diff_name].items()}
        xp_trait_ap_ids = [item_table[n].id for n in _DG_XPT]
        xp_trait_multiplier = list(_DG_XPM)
        xp_trait_min_wl = list(_DG_XPMINWL)

        # Per-stage element/monster lists for the in-game field tooltip.
        # Derived from per-stage Count fields in rulesdata_levels.py.
        # Members of eNonMonsters (Shadow / Specter / etc.) feed the
        # "monsters" tooltip column; everything else feeds "elements".
        # Tower / Wall / Wizard Stash are universal basics with no Count
        # field, so they fall out automatically.
        from .requirement_tokens import element_prefix_map
        from .rules import _element_count_field

        monster_names = set(element_prefix_map.get("eNonMonsters", []))
        stage_elements: Dict[str, List[str]] = {}
        stage_monsters: Dict[str, List[str]] = {}
        for token, names in element_prefix_map.items():
            if len(names) != 1:
                continue  # group tokens (eNonMonsters) handled via membership above
            elem_name = names[0]
            if elem_name == "Wizard Stash":
                continue
            field = _element_count_field(elem_name)
            target = stage_monsters if elem_name in monster_names else stage_elements
            for sid, data in LEVEL_DATA.items():
                if data.get(field, 0) > 0:
                    target.setdefault(sid, []).append(elem_name)
        for v in stage_elements.values():
            v.sort()
        for v in stage_monsters.values():
            v.sort()

        _timing_log(f"p{self.player} fill_slot_data: {(_t.perf_counter()-_t0)*1000:.1f} ms")
        return {
            "goal":                  self.options.goal.value,
            "difficulty":            self.options.difficulty.value,
            "field_parents":         field_parents,
            "field_beaten_floors":   field_beaten_floors,
            # Derived-WL inputs for the mod (mirror difficulty_gates.derived_wl).
            "wl_eff_xp":             wl_eff_xp,
            "xp_trait_ap_ids":       xp_trait_ap_ids,
            "xp_trait_multiplier":   xp_trait_multiplier,
            "xp_trait_min_wl":       xp_trait_min_wl,
            "starting_stages":       sorted(self.start_sids),
            "field_token_placement": self.options.field_token_placement.value,
            "xp_tome_bonus":         self.options.xp_tome_bonus.value,
            # Fixed SP value granted by each SP item, indexed by AP id offset
            # from 1700: [Small, Medium, Big, Single]. Constant every seed
            # (see items_skillpoints.SP_ITEMS). The mod uses this for grant
            # amounts and for the in-mod skillPoints:N achievement-gate counter.
            "sp_bundle_values":      list(getattr(self, "sp_bundle_values", [5, 25, 250, 1])),
            "tattered_scroll_levels": tattered_levels,
            "worn_tome_levels":       worn_levels,
            "ancient_grimoire_levels": ancient_levels,
            "token_map":             token_map,
            "free_stages":           free_stages,
            # Per-stage logic (WIZLOCK skills, prereq Field tokens, talisman
            # row/column counts, skillPoints, etc.) lives in logic.json —
            # generated by py-scripts/generate_ap_data.py and embedded in
            # the mod SWF. slot_data only carries options and goal data now.
            "logic_rules_version":   3,
            "skill_categories":      SKILL_CATEGORIES,
            "stage_elements":        stage_elements,
            "stage_monsters":        stage_monsters,
            "talisman_map":          talisman_map,
            "talisman_name_map":     talisman_name_map,
            "talisman_charge_map":   talisman_charge_map,
            "wiz_stash_tal_data":    wiz_stash_tal_data,
            # Progression talisman: the 25-fragment set the mod unlocks + slots
            # at start. Each entry: {slot, seed, rarity, type, upgrade_level,
            # tal_data:"seed/rarity/type/upgradeLevel"}. Deterministic per seed
            # (built in generate_early). Mod feeds tal_data to TalismanFragment.
            "progression_talisman_set": getattr(self, "talisman_set", []),
            "shadow_core_map":       shadow_core_map,
            "shadow_core_name_map":  shadow_core_name_map,
            "achievement_required_effort": self.options.achievement_required_effort.value,
            "grindy_achievements":   self.options.grindy_achievements.value,
            "disable_endurance":       bool(self.options.disable_endurance.value),
            "disable_trial":           bool(self.options.disable_trial.value),
            "starting_wizard_level":   self.options.starting_wizard_level.value,
            "starting_overcrowd":      bool(self.options.starting_overcrowd.value),
            # Granularity settings for the three gating-item categories.
            # Mod uses these to interpret coarser items (e.g. a per_tile stash
            # key unlocks every stash with that prefix). Each granularity has
            # a "_progressive" sibling: a single fungible item id is added N
            # times to the pool; the Nth received copy unlocks the Nth entry
            # in PROGRESSIVE_TILE_ORDER (for per_tile variants) or in the
            # per-stage progressive order (tile playOrder x within-tile
            # alphabetical).
            #   field_token_granularity: 0=per_stage, 1=per_stage_progressive,
            #                            2=per_tile,  3=per_tile_progressive
            #   stash_key_granularity:   0=off, 1=per_tile, 2=per_tile_progressive,
            #                            5=global
            #     (per_stage retired; encoding now mirrors gem_pouch_granularity)
            #   gem_pouch_granularity:   0=off, 1=per_tile, 2=per_tile_progressive,
            #                            5=global
            "field_token_granularity": self.options.field_token_granularity.value,
            "stash_key_granularity":   self.options.stash_key_granularity.value,
            "gem_pouch_granularity":   self.options.gem_pouch_granularity.value,
            # Canonical play order — used for distinct gempouch ID assignment
            # (apId 626 + idx in this list) and for UI display ordering.
            "gem_pouch_play_order":    list(GEM_POUCH_PLAY_ORDER),
            # Canonical per-stage progressive order (kept for backward compat
            # with older mod builds; the starter-first variant below should be
            # used by all new progressive-mode logic).
            "stage_progressive_order": [
                s for prefix in GEM_POUCH_PLAY_ORDER
                for s in sorted(
                    st["str_id"] for st in GAME_DATA["stages"]
                    if st["str_id"][0] == prefix
                )
            ],
            # Starter-aware progressive orders — the Nth copy of a progressive
            # item unlocks the Nth entry of the matching list below. Position
            # 0 is always the starter's own group, so a single precollected
            # copy lands the player exactly on the starter and the first
            # *received* copy unlocks the next group in canonical order.
            "progressive_tile_order":  _gating.progressive_tile_order_for_starter(self.start_sids),
            "progressive_stage_order": _gating.progressive_stage_order_for_starter(self.start_sids),
            # Singleton item ids for each progressive variant. The mod uses
            # these to recognize which apId is "the progressive item" for
            # a given category and granularity, then count-tracks via
            # AV.sessionData.getItemCount(apId).
            "gem_pouch_progressive_id":             item_table["Progressive Gempouch"].id,
            "field_token_per_stage_progressive_id": item_table["Progressive Field Token (per-stage)"].id,
            "field_token_per_tile_progressive_id":  item_table["Progressive Field Token (per-tile)"].id,
            "stash_key_per_stage_progressive_id":   item_table["Progressive Stash Stage Key"].id,
            "stash_key_per_tile_progressive_id":    item_table["Progressive Stash Tile Key"].id,
            # Mod-only QoL: extra shadow cores per wave reached. Pure pass-through
            # to the client — no effect on items, locations, or logic.
            "extra_shadow_cores_per_wave":  self.options.extra_shadow_cores_per_wave.value,
            "enemy_hp_multiplier":          self.options.enemy_hp_multiplier.value,
            "enemy_armor_multiplier":       self.options.enemy_armor_multiplier.value,
            "enemy_shield_multiplier":      self.options.enemy_shield_multiplier.value,
            "enemies_per_wave_multiplier":  self.options.enemies_per_wave_multiplier.value,
            "extra_wave_count":             self.options.extra_wave_count.value,
            "fields_required":              self.options.fields_required.value,
            # Resolved absolute stage count for the active goal. Mod uses this
            # as the FieldCount/FieldPercentage threshold directly — no
            # client-side math, no risk of floor/ceil drift against rules.py.
            # 0 for goals that don't gate on a stage count.
            "fields_required_count":        _resolve_fields_required_count(self),
            "death_link":              bool(self.options.death_link.value),
            "death_link_punishment":   self.options.death_link_punishment.value,
            "gem_loss_percent":        self.options.gem_loss_percent.value,
            "wave_surge_count":        self.options.wave_surge_count.value,
            "wave_surge_gem_level":    self.options.wave_surge_gem_level.value,
            "spawn_horde_count":       self.options.spawn_horde_count.value,
            "spawn_special_elements":  sorted(self.options.spawn_special_elements.value),
            "spawn_special_count":     self.options.spawn_special_count.value,
            "death_link_grace_period": self.options.death_link_grace_period.value,
            "death_link_cooldown":     self.options.death_link_cooldown.value,
        }
