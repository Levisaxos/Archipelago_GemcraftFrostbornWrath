package tracker {
    import Bezel.Logger;
    import com.giab.games.gcfw.GV;
    import data.AV;
    import data.SessionData;

    /**
     * Mirrors apworld/gcfw/rules.py to determine which stages are currently
     * in logic based on collected items.  Stage rule data ships in
     * mods/ArchipelagoMod/src/data/json/logic.json — generated from apworld
     * by do not commit/py-scripts/generate_logic_json.py — so the apworld
     * stays the single source of truth.
     *
     * Reads item state from AV.sessionData (populated by onItem calls).
     * After every recompute, writes the result to AV.sessionData.fieldsInLogic
     * so UI components can read it without holding a reference to this class.
     *
     * In-logic algorithm (matches apworld rules.set_rules _STAGE_CLEAR_RULES + the vanilla parent gate):
     *   A free stage (slot_data free_stages: the starter group) is always in logic. Any other stage is in logic iff every condition holds:
     *     1. Its own field token is held (tokensByStrId; granularity resolved on grant).
     *     2. WIZLOCK gate (stageSkills[sid]) is met. In current data that is only `gemPouch:<prefix>` on every stage.
     *     3. Vanilla parent gate: fieldParents[sid] (if any) is itself in logic (recursive, so the whole vanilla ancestor chain holds). fieldParents ships empty under progressive field tokens.
     *     3.5 Fields-beaten floor: at least fieldBeatenFloors[sid] fields are in logic (per-tile, applies under every token granularity). recompute() iterates to a fixpoint since the count depends on the in-logic set.
     *     4. stageRequirements[sid] (DNF) passes. In current data only L5 (sBeam/sBolt/sBarrage/sFreeze) and P5 (sTraps); any Field_<sid> entry recurses and is skipped under progressive field tokens.
     * The derived wizard level is no longer a gate (display only, see derivedWizardLevel).
     */
    public class FieldLogicEvaluator {

        private var _logger:Logger;
        private var _modName:String;

        // Set once by ArchipelagoMod after both evaluators exist. Used by
        // _requirementsGateMet to delegate skill / trait / element / counter
        // token resolution back to the shared resolver in LogicEvaluator,
        // keeping prefix maps in one place. Field_<sid> entries are still
        // handled locally via _stageReachable so the recursion uses the
        // live computation rather than the cached fieldsInLogic snapshot.
        private var _logicEvaluator:LogicEvaluator;

        // Logic data from logic.json (loaded by ServerData.loadLogicFromJSON).
        private var _stageSkills:Object;         // strId -> Array<WIZLOCK skill string>
        private var _stageRequirements:Object;   // strId -> Array<requirement string>
        private var _matchingTalismans:Object;   // { grid, rows, columns } or null
        private var _freeStages:Object = {};     // strId -> true

        private var _dirty:Boolean = true;
        private var _inLogicByStrId:Object = {};
        // Logical (derived) wizard level from the LAST recompute — a pure
        // function of collected items, cached so derivedWizardLevel() is O(1)
        // between item changes. Only achievement floors still use it; it is
        // derived from the final in-logic set (see recompute()).
        private var _derivedWl:int = 0;
        // Re-entrancy guard: a nested recompute() (e.g. a stat-counter stage
        // requirement routing back through LogicEvaluator) returns immediately
        // and reads the in-progress _inLogicByStrId rather than corrupting it.
        private var _computing:Boolean = false;
        // Fields-in-logic count the CURRENT recompute pass checks floors
        // against (fixed for the pass, so memoisation stays valid).
        private var _floorCount:int = 0;
        private var _levelStats:Object = {};  // strId -> {GiantMaxHP, ReaverMaxHP, ...}
        private var _stageElements:Object = {};  // strId -> Array<String>
        private var _stageMonsters:Object = {};  // strId -> Array<String>
        private var _elementToStages:Object = {}; // element name -> Array<String>
        private var _monsterToStages:Object = {}; // monster name -> Array<String>

        // Ritual Battle Trait AP id (matches apworld). Used by
        // isMonsterInLogic to gate non-monster creature checks (Shadow /
        // Specter / Spire / Wraith / Wizard Hunter / Apparition).
        // NOTE: per current game behaviour these creatures spawn naturally
        // on their listed stages without Ritual; Ritual only amplifies.
        // The gate below is a legacy stricter check — review when
        // refactoring achievement-side logic.
        public static const RITUAL_TRAIT_AP_ID:int = 814;

        public function FieldLogicEvaluator(logger:Logger, modName:String) {
            _logger  = logger;
            _modName = modName;
        }

        public function setLogicEvaluator(le:LogicEvaluator):void {
            _logicEvaluator = le;
        }

        /**
         * Feed logic data from logic.json.
         * Call once after the Connected packet (ServerData has loaded JSON).
         */
        public function configure(stageSkills:Object,
                                  stageRequirements:Object,
                                  matchingTalismans:Object,
                                  freeStages:Array):void {
            _stageSkills         = stageSkills != null ? stageSkills : {};
            _stageRequirements   = stageRequirements != null ? stageRequirements : {};
            _matchingTalismans   = matchingTalismans;
            _freeStages          = {};
            if (freeStages != null) {
                for each (var sid:String in freeStages) {
                    _freeStages[sid] = true;
                }
            }
            _dirty = true;

            // Invariant-1 parity check: confirm the ported WL curve reproduces
            // the apworld's reference values. Logs once per connect; a non-empty
            // result means the AS3 transcription drifted from difficulty_gates.py.
            var wlErr:String = WizardLevelCalc.selfTest();
            if (_logger != null) {
                if (wlErr.length == 0)
                    _logger.log(_modName, "WizardLevelCalc self-test: OK");
                else
                    _logger.log(_modName, "WizardLevelCalc self-test FAILED: " + wlErr);
            }
        }

        public function markDirty():void { _dirty = true; }

        /** The player's LIVE in-game wizard level (the game's own value).
         *  NOTE: logic gates NO LONGER use this — they use derivedWizardLevel()
         *  so the tracker matches the apworld (which computes WL from cleared
         *  fields, not the live level). Kept as a fallback + for display. */
        public function currentWizardLevel():int {
            try {
                if (GV.ppd != null) return int(GV.ppd.getWizLevel());
            } catch (e:Error) {}
            return 0;
        }

        /**
         * DERIVED wizard level — the logic WL, used for achievement floors only. Mirrors apworld
         * difficulty_gates.derived_wl bit-for-bit (validated by wl_test_vectors):
         *   levelFromXp( sum(wlEffXp[strId] over CLEARABLE-IN-LOGIC fields) * mult[n] )
         *
         * "Clearable in logic" — NOT "actually beaten in-game". The apworld
         * derives WL from the "<sid> Cleared" events, which are collected as
         * soon as a stage is REACHABLE (its Journey access rule passes): the
         * fill/tracker assumes a stage you can reach can be beaten, so its XP
         * counts. Reading the live "which fields did the player actually
         * finish" state instead would make the mod lag UT. n = how many of
         * xpTraitApIds are held (cap 4).
         *
         * Value is computed inside recompute() and cached in _derivedWl, so
         * this is O(1) between item changes. Falls back to the live level only
         * if slot_data hasn't shipped wlEffXp yet (pre-Connected), so early UI
         * never divides by null.
         */
        public function derivedWizardLevel():int {
            var opts:Object = (AV.serverData != null) ? AV.serverData.serverOptions : null;
            var effXp:Object = (opts != null) ? opts.wlEffXp : null;
            if (effXp == null || GV.ppd == null || GV.stageCollection == null)
                return currentWizardLevel();
            recompute();
            return _derivedWl;
        }

        /**
         * Logical WL from the CURRENT _inLogicByStrId set. Sums wlEffXp over
         * every stage flagged in logic, applies the XP-trait multiplier, and
         * runs the shared WL curve. Assumes _inLogicByStrId is populated
         * (called at the end of recompute).
         */
        private function _deriveWlFromInLogic():int {
            var opts:Object = (AV.serverData != null) ? AV.serverData.serverOptions : null;
            var effXp:Object = (opts != null) ? opts.wlEffXp : null;
            if (effXp == null)
                return currentWizardLevel();

            var base:Number = 0;
            for (var sid:String in _inLogicByStrId) {
                if (_inLogicByStrId[sid] !== true)
                    continue;
                var x:* = effXp[sid];
                if (x != null)
                    base += Number(x);
            }

            var n:int = _heldXpTraitCount();
            var mult:Array = opts.xpTraitMultiplier as Array;
            var minWl:Array = opts.xpTraitMinWl as Array;
            return WizardLevelCalc.derivedWl(base, n, mult, minWl);
        }

        /** Number of the XP-scaling traits (xpTraitApIds) the player holds. */
        private function _heldXpTraitCount():int {
            var opts:Object = (AV.serverData != null) ? AV.serverData.serverOptions : null;
            if (opts == null || AV.sessionData == null)
                return 0;
            var n:int = 0;
            var traitIds:Array = opts.xpTraitApIds as Array;
            if (traitIds != null) {
                for each (var tid:* in traitIds) {
                    if (AV.sessionData.getItemCount(int(tid)) > 0)
                        n++;
                }
            }
            return n;
        }

        /**
         * The vanilla ancestors of strId the player has NOT yet beaten in Journey, root first: the fields to beat before strId's parent gate is met.
         * Uses fields ACTUALLY beaten, not the in-logic set, because this answers "what do I still have to do".
         * Returns [] when strId is beaten, has no parent (starter group / root), or slot_data hasn't shipped the parents yet.
         */
        public function fieldsToBeatFor(strId:String):Array {
            if (_isFieldBeatenJourney(strId))
                return [];
            var chain:Array = [];
            var sid:String = _fieldParent(strId);
            var guard:int = 0;
            while (sid != null && guard++ < 200) {
                if (!_isFieldBeatenJourney(sid))
                    chain.unshift(sid);
                sid = _fieldParent(sid);
            }
            return chain;
        }

        public function get hasRules():Boolean { return _stageRequirements != null; }

        /** True if this stage is a free/tutorial stage (W1-W4, always reachable). */
        public function isFreeStage(strId:String):Boolean {
            return _freeStages[strId] == true;
        }

        // -----------------------------------------------------------------------
        // Public queries

        /**
         * True iff the stage can be entered: a free/starter stage, or its field token is held.
         * No vanilla parent gate (the mod lets you play any field whose token you hold), no WIZLOCK skill gate, no gem pouch, no requirements.
         * Mirrors the apworld's `_can_enter_stage_cached` (token only).
         * Backs `field_need: "enter"` / `"engage"` achievements.
         */
        public function isStageEnterable(strId:String):Boolean {
            if (_freeStages[strId] == true)
                return true;
            if (AV.sessionData == null)
                return false;
            var tokens:Object = AV.sessionData.tokensByStrId;
            return tokens != null && tokens[strId] == true;
        }

        /**
         * True iff gems are usable on this stage: pouch gating off, a free/starter
         * stage (Hollow Gems substitute), or the pouch for its tile is held.
         * Mirrors the apworld's per-stage `pouch_ok`.
         */
        public function isStagePouchUsable(strId:String):Boolean {
            // ENGAGE also needs the stage's fields-beaten floor (the apworld
            // folds it into the same per-stage pouch rule). Enter is ungated.
            var floor:int = fieldBeatenFloor(strId);
            if (floor > 0 && countFieldsInLogic() < floor)
                return false;
            if (_pouchMode() == 0)
                return true;
            if (_freeStages[strId] == true)
                return true;
            if (strId == null || strId.length == 0 || AV.sessionData == null)
                return false;
            return AV.sessionData.hasPouchForPrefix(strId.charAt(0));
        }

        /** True iff some stage is enter-able AND has usable gems: the unbound form of `field_need: "engage"`. Mirrors the apworld's `_any_engageable_stage`. */
        public function anyEngageableStage():Boolean {
            if (GV.stageCollection == null || GV.stageCollection.stageMetas == null)
                return false;
            for each (var meta:* in GV.stageCollection.stageMetas) {
                if (meta == null || meta.strId == null)
                    continue;
                var sid:String = String(meta.strId);
                if (isStageEnterable(sid) && isStagePouchUsable(sid))
                    return true;
            }
            return false;
        }

        /** Number of stages currently in logic — the tracker's mirror of the apworld's held "<sid> Cleared" count. */
        public function countFieldsInLogic():int {
            recompute();
            var n:int = 0;
            for (var sid:String in _inLogicByStrId) {
                if (_inLogicByStrId[sid] === true)
                    n++;
            }
            return n;
        }

        /** True if this stage is currently reachable (in logic). */
        public function isStageInLogic(strId:String):Boolean {
            recompute();
            return _inLogicByStrId[strId] == true;
        }

        /**
         * True if the stage is reachable AND at least one of the provided missing
         * locations is reachable.  Used by StageTinter (per-frame) and ModButtons.
         *
         * Per-check reachability:
         *   - Journey: stage in logic (token + pouch + parent + L5/P5 prereqs)
         *   - Stash:   stage in logic + Wizard Stash key item
         */
        public function stageHasInLogicMissing(strId:String,
                                               journeyMissing:Boolean,
                                               stashMissing:Boolean):Boolean {
            // Journey: stage clearable (in logic).
            if (journeyMissing && canCompleteStage(strId))
                return true;
            // Stash: same clearability PLUS the Wizard Stash Key item
            // (isStashGateMet) — mirrors the apworld, which gates the stash
            // location on state.has(stash_key). Without this the stash orb / line
            // showed green even with no key.
            if (stashMissing && isStashGateMet(strId))
                return true;
            return false;
        }

        /** True iff the stage is in logic (see the class header). Mirrors the apworld's Journey access rule, which the stash rule shares (plus its key). */
        public function canCompleteStage(strId:String):Boolean {
            recompute();
            return _inLogicByStrId[strId] == true;
        }

        /**
         * True if any in-logic stage has at least minWaveCount total waves.
         *
         * Reads WaveCount directly from _levelStats so the check sees free
         * stages (W1-W4) too — they aren't in _stageRequirements but are in _levelStats
         * and _inLogicByStrId, so a tier-table-driven version would miss them.
         * Used by "beforeWave:N" (must beat the stage before wave N) — gates
         * on the stage actually having N+ waves to happen-before.
         */
        public function hasInLogicFieldWithMinWaves(minWaveCount:int):Boolean {
            recompute();
            if (_levelStats == null) return false;
            for (var sid:String in _levelStats) {
                if (_inLogicByStrId[sid] == true
                        && int(_levelStats[sid].WaveCount) >= minWaveCount) {
                    return true;
                }
            }
            return false;
        }

        /**
         * True if any in-logic stage lets the player call at least minCount waves early in a single battle.
         *
         * Uses VANILLA CallableWaveCount, where linked-wave pairs (game's isLinkedToNext) count as ONE call. NOTE: no longer wired to minWave:N — the LinkedWaveEarlyCredit patch restores full credit for linked followers, so minWave now gates on total WaveCount (see LogicEvaluator + apworld requirement_tokens.py). Kept for possible future precise "call exactly N early" gating that wants the vanilla cap; unused today.
         */
        public function hasInLogicFieldWithMinCallableWaves(minCount:int):Boolean {
            recompute();
            if (_levelStats == null) return false;
            for (var sid:String in _levelStats) {
                if (_inLogicByStrId[sid] == true
                        && int(_levelStats[sid].CallableWaveCount) >= minCount) {
                    return true;
                }
            }
            return false;
        }

        /** Load per-level monster stat data from achievement_logic.json. */
        public function setLevelStats(stats:Object):void {
            _levelStats = stats || {};
        }

        /** Per-stage element/monster lists from slot_data (for UI tooltips). */
        public function setStageElements(elements:Object, monsters:Object):void {
            _stageElements = elements != null ? elements : {};
            _stageMonsters = monsters != null ? monsters : {};
            _elementToStages = _buildInverse(_stageElements);
            _monsterToStages = _buildInverse(_stageMonsters);
            _gemToStages = null; // rebuilt lazily from serverData on next query
        }

        public function getStageElements(strId:String):Array {
            var a:Array = _stageElements[strId] as Array;
            return a != null ? a : [];
        }

        public function getStageMonsters(strId:String):Array {
            var a:Array = _stageMonsters[strId] as Array;
            return a != null ? a : [];
        }

        /** True if at least one stage that has this element can be completed
         *  (stage in logic).  Mirrors apworld _eval_element_reachable,
         *  which derives stages from <Pascal>Count fields in
         *  rulesdata_levels.py and requires WIZLOCK skills for completion. */
        public function isElementInLogic(elemName:String):Boolean {
            if (elemName == "Drop Holder" && !hasBoltSkill())
                return false;
            var stages:Array = _elementToStages[elemName] as Array;
            if (stages == null || stages.length == 0) return true;
            for each (var sid:String in stages) {
                if (canCompleteStage(sid)) return true;
            }
            return false;
        }

        // Drop Holders are opened only by Bolt shots (DropHolder.takeDamage
        // consumes the bolt-shot counter), so any element gate touching them
        // must additionally require the Bolt Skill AP item.
        private static const BOLT_SKILL_AP_ID:int = 700 + 15; // SKILL_NAMES index of "Bolt"

        public function hasBoltSkill():Boolean {
            return AV.sessionData.hasItem(BOLT_SKILL_AP_ID);
        }

        /** True if Ritual is held AND at least one stage that hosts this
         *  non-monster creature can be completed. Legacy stricter check —
         *  apworld no longer ties these creatures to Ritual (they spawn
         *  naturally on their listed stages); this gate may need to relax
         *  when achievement-side logic is refactored. */
        public function isMonsterInLogic(monName:String):Boolean {
            if (!AV.sessionData.hasItem(RITUAL_TRAIT_AP_ID)) return false;
            var stages:Array = _monsterToStages[monName] as Array;
            if (stages == null || stages.length == 0) return true;
            for each (var sid:String in stages) {
                if (canCompleteStage(sid)) return true;
            }
            return false;
        }

        /**
         * Returns one entry per skill requirement on this stage as
         * [text:String, met:Boolean].  Empty array if the stage has no skill
         * requirements (or rules haven't loaded yet).
         */
        public function getStageSkillsStatus(strId:String):Array {
            if (_stageSkills == null) return [];
            var required:Array = _stageSkills[strId] as Array;
            if (required == null || required.length == 0) return [];

            var pouchMode:int = _pouchMode();
            var out:Array = [];
            for each (var skillName:String in required) {
                var lower:String = skillName.toLowerCase().split(" ").join("");
                if (lower.indexOf("gemskills:") == 0) {
                    if (pouchMode != 0)
                        continue; // pouches replace the gem-skill gate — hide
                    var need:int = int(skillName.split(":")[1]);
                    var have:int = int(AV.sessionData.skillCountByCategory["gems"]);
                    out.push([need + " gem skills (" + have + "/" + need + ")", have >= need]);
                    continue;
                }
                if (lower.indexOf("gempouch:") == 0) {
                    if (pouchMode == 0)
                        continue; // gating off — pouch line is meaningless
                    var pouchPrefix:String = skillName.split(":")[1];
                    if (pouchPrefix == null)
                        continue;
                    pouchPrefix = _trimStr(pouchPrefix);
                    out.push(["Gempouch (" + pouchPrefix + ")", AV.sessionData.hasPouchForPrefix(pouchPrefix)]);
                    continue;
                }
                var idx:int = SessionData.SKILL_NAMES.indexOf(skillName);
                if (idx >= 0) {
                    out.push([skillName, AV.sessionData.hasItem(700 + idx)]);
                }
            }
            return out;
        }

        private function _buildInverse(perStage:Object):Object {
            var out:Object = {};
            for (var sid:String in perStage) {
                var arr:Array = perStage[sid] as Array;
                if (arr == null) continue;
                for each (var name:String in arr) {
                    if (out[name] == null) out[name] = [];
                    (out[name] as Array).push(sid);
                }
            }
            return out;
        }

        // ── Game Elements window: requirement -> matching fields ─────────────

        // Gem filter display names (RequirementIconRegistry) -> the short gem
        // labels stored in serverData.stageAvailableGems (logic.json).
        private static const GEM_DISPLAY_TO_RAW:Object = {
            "Crit Hit":      "Crit",
            "Mana Leech":    "Leech",
            "Bleeding":      "Bleed",
            "Armor Tearing": "Armor Tear",
            "Poison":        "Poison",
            "Slowing":       "Slow"
        };

        private var _gemToStages:Object; // gem label -> Array<strId>, built lazily

        /**
         * strIds that contain EVERY selected requirement name (AND). Returns a
         * strId -> true set. An empty selection yields an empty set — the caller
         * decides what "no filter" should show.
         */
        public function getStagesMatching(names:Array):Object {
            if (names == null || names.length == 0) return {};

            var lists:Array = [];
            for each (var nm:String in names) {
                var stages:Array = _stagesForRequirement(nm);
                if (stages == null || stages.length == 0) return {}; // AND can't be met
                lists.push(stages);
            }

            // Seed with the first list, then intersect the rest.
            var candidate:Object = {};
            for each (var s0:String in (lists[0] as Array)) candidate[s0] = true;
            for (var i:int = 1; i < lists.length; i++) {
                var next:Object = {};
                for each (var s:String in (lists[i] as Array)) {
                    if (candidate[s] == true) next[s] = true;
                }
                candidate = next;
            }
            return candidate;
        }

        /** The label a filter name appears under in getFieldContents lines — gems use their short label ("Crit Hit" -> "Crit"), everything else its own name. */
        public function getContentsLabel(name:String):String {
            var raw:String = GEM_DISPLAY_TO_RAW[name];
            return (raw != null) ? raw : name;
        }

        // Game Elements count filters in display order, and each one's level_stats key.
        public static const COUNT_FILTERS:Array = ["Reaver", "Swarmling", "Giant", "Waves"];
        private static const COUNT_FILTER_STAT:Object = {
            "Reaver":    "ReaverCount",
            "Swarmling": "SwarmlingCount",
            "Giant":     "GiantCount",
            "Waves":     "WaveCount"
        };

        /** True for a filter matched by an "at least N" count (monster type or waves) rather than by presence. */
        public static function isCountFilter(name:String):Boolean {
            return COUNT_FILTER_STAT.hasOwnProperty(name);
        }

        /** strIds with at least `min` of a count filter's monster type / waves, as a strId -> true set. Reads level stats, so free stages (W1-W4) are included. */
        public function getStagesWithMinCount(name:String, min:int):Object {
            var out:Object = {};
            for (var sid:String in _levelStats) {
                if (_countFilterValue(sid, name) >= min)
                    out[sid] = true;
            }
            return out;
        }

        private function _countFilterValue(strId:String, name:String):int {
            var stats:Object = (_levelStats != null) ? _levelStats[strId] : null;
            var key:String = COUNT_FILTER_STAT[name];
            if (stats == null || key == null)
                return 0;
            return int(stats[key]);
        }

        private function _stagesForRequirement(name:String):Array {
            if (_elementToStages[name] != null) return _elementToStages[name] as Array;
            if (_monsterToStages[name] != null) return _monsterToStages[name] as Array;
            var raw:String = GEM_DISPLAY_TO_RAW[name];
            if (raw != null) return _gemStages(raw);
            return null;
        }

        private function _gemStages(raw:String):Array {
            if (_gemToStages == null) {
                _gemToStages = {};
                var byStage:Object = (AV.serverData != null) ? AV.serverData.stageAvailableGems : null;
                if (byStage != null) {
                    for (var sid:String in byStage) {
                        var gems:Array = byStage[sid] as Array;
                        if (gems == null) continue;
                        for each (var g:String in gems) {
                            if (_gemToStages[g] == null) _gemToStages[g] = [];
                            (_gemToStages[g] as Array).push(sid);
                        }
                    }
                }
            }
            // A field's gems only exist for the player if they hold the gempouch
            // for it (else just the hollow gem) — filter to pouch-accessible
            // stages so gem filters don't match fields you can't gem up.
            var all:Array = _gemToStages[raw] as Array;
            if (all == null) return null;
            var out:Array = [];
            for each (var stg:String in all) {
                if (_hasGemAccess(stg)) out.push(stg);
            }
            return out;
        }

        /** Can the player create the field's real gems here? True when gempouch
         *  gating is off, or the pouch for this stage is collected. */
        private function _hasGemAccess(strId:String):Boolean {
            var so:* = (AV.serverData != null) ? AV.serverData.serverOptions : null;
            var pouchMode:int = (so != null) ? int(so.gemPouchGranularity) : 0;
            if (pouchMode == 0) return true; // gating off — vanilla gems available
            return AV.sessionData.hasPouchForStage(strId);
        }

        /**
         * Everything present on a field (elements + monsters + gems), each as
         * "Name" or "Name xN" when a count is known. Drives the hover tooltip in
         * the Game Elements window.
         */
        public function getFieldContents(strId:String):Array {
            var out:Array = [];
            for each (var el:String in getStageElements(strId)) {
                if (el == "Tower" || el == "Wall") continue;
                var ec:int = getStageElementCount(strId, el);
                out.push(ec > 0 ? (el + " x" + ec) : el);
            }
            for each (var mo:String in getStageMonsters(strId)) {
                var moc:int = getStageElementCount(strId, mo);
                out.push(moc > 0 ? (mo + " x" + moc) : mo);
            }
            // Wave and monster-type totals, labelled like the count filters so the tooltip can highlight them.
            for each (var cf:String in COUNT_FILTERS) {
                var cfn:int = _countFilterValue(strId, cf);
                if (cfn > 0)
                    out.push(cf + " x" + cfn);
            }
            var byStage:Object = (AV.serverData != null) ? AV.serverData.stageAvailableGems : null;
            var gemsArr:Array = (byStage != null) ? byStage[strId] as Array : null;
            if (gemsArr != null && gemsArr.length > 0) {
                // Mirror the in-game gem availability: real gems only with the
                // pouch; free starter stages fall back to the hollow gem; other
                // stages without the pouch show no gems at all.
                if (_hasGemAccess(strId))
                    out.push("Gems: " + (gemsArr.join(", ")));
                else if (isFreeStage(strId))
                    out.push("Gems: Hollow gem only (no pouch)");
            }
            return out;
        }

        /** True if any in-logic field has max(GiantMaxHP, ReaverMaxHP) >= threshold. */
        public function hasInLogicFieldWithMinMonsterHP(threshold:int):Boolean {
            recompute();
            for (var sid:String in _levelStats) {
                if (_inLogicByStrId[sid] == true) {
                    var s:Object = _levelStats[sid];
                    if (Math.max(int(s.GiantMaxHP), int(s.ReaverMaxHP)) >= threshold) return true;
                }
            }
            return false;
        }

        /** True if any in-logic field has max(GiantMaxArmor, ReaverMaxArmor) >= threshold. */
        public function hasInLogicFieldWithMinMonsterArmor(threshold:int):Boolean {
            recompute();
            for (var sid:String in _levelStats) {
                if (_inLogicByStrId[sid] == true) {
                    var s:Object = _levelStats[sid];
                    if (Math.max(int(s.GiantMaxArmor), int(s.ReaverMaxArmor)) >= threshold) return true;
                }
            }
            return false;
        }

        /** True if any in-logic field has MonsterCount >= threshold. */
        public function hasInLogicFieldWithMinMonsters(threshold:int):Boolean {
            recompute();
            for (var sid:String in _levelStats) {
                if (_inLogicByStrId[sid] == true && int(_levelStats[sid].MonsterCount) >= threshold) return true;
            }
            return false;
        }

        /** True if any in-logic field has SwarmlingMaxArmor >= threshold. */
        public function hasInLogicFieldWithMinSwarmlingArmor(threshold:int):Boolean {
            recompute();
            for (var sid:String in _levelStats) {
                if (_inLogicByStrId[sid] == true && int(_levelStats[sid].SwarmlingMaxArmor) >= threshold) return true;
            }
            return false;
        }

        /** True if any in-logic field has SwarmlingCount >= threshold. */
        public function hasInLogicFieldWithMinSwarmlings(threshold:int):Boolean {
            recompute();
            for (var sid:String in _levelStats) {
                if (_inLogicByStrId[sid] == true && int(_levelStats[sid].SwarmlingCount) >= threshold) return true;
            }
            return false;
        }

        /** True if any in-logic field has GiantCount >= threshold. */
        public function hasInLogicFieldWithMinGiants(threshold:int):Boolean {
            recompute();
            for (var sid:String in _levelStats)
            {
                if (_inLogicByStrId[sid] == true && int(_levelStats[sid].GiantCount) >= threshold)
                {
                    return true;
                }
            }
            return false;
        }

        /** True if any in-logic field has ReaverCount >= threshold. */
        public function hasInLogicFieldWithMinReavers(threshold:int):Boolean {
            recompute();
            for (var sid:String in _levelStats)
            {
                if (_inLogicByStrId[sid] == true && int(_levelStats[sid].ReaverCount) >= threshold)
                {
                    return true;
                }
            }
            return false;
        }

        /** True if any in-logic field has the named element count >= threshold.
         *  `fieldNamePascal` is the element name in PascalCase without spaces;
         *  the level-stat key is `<fieldNamePascal>Count`. */
        public function hasInLogicFieldWithElementCount(fieldNamePascal:String, threshold:int):Boolean {
            if (fieldNamePascal == "DropHolder" && !hasBoltSkill())
                return false;
            recompute();
            var key:String = fieldNamePascal + "Count";
            for (var sid:String in _levelStats)
            {
                if (_inLogicByStrId[sid] == true && int(_levelStats[sid][key]) >= threshold)
                {
                    return true;
                }
            }
            return false;
        }

        /** True if a SPECIFIC stage has `<fieldNamePascal>Count >= threshold`.
         *  Used by gates that need to check element availability on a known
         *  stage (e.g. eWizardTower, which is gated by the stage's stash key
         *  on top of the count). */
        public function stageHasElementCount(strId:String, fieldNamePascal:String, threshold:int):Boolean {
            var stats:Object = _levelStats != null ? _levelStats[strId] : null;
            if (stats == null) return false;
            return int(stats[fieldNamePascal + "Count"]) >= threshold;
        }

        /** Per-stage count for an element or monster (display name with
         *  spaces, e.g. "Monster Nest"). Mirrors apworld _element_count_field:
         *  split on spaces, capitalise the first char of each word, join,
         *  read `<Pascal>Count` from the stage's level stats. Returns 0 when
         *  level stats for the stage haven't loaded. */
        public function getStageElementCount(strId:String, elemName:String):int {
            var stats:Object = _levelStats != null ? _levelStats[strId] : null;
            if (stats == null) return 0;
            return int(stats[_elementPascal(elemName) + "Count"]);
        }

        private static function _elementPascal(name:String):String {
            if (name == null) return "";
            var parts:Array = name.split(" ");
            var out:String = "";
            for each (var p:String in parts) {
                if (p == null || p.length == 0) continue;
                out += p.charAt(0).toUpperCase() + p.substring(1);
            }
            return out;
        }

        /** True if any in-logic field has MonstersBeforeWave12 >= threshold.
         *  The dedicated field is populated by a simulator from the
         *  decompiled stage data; mirrors the apworld gate exactly. */
        public function hasInLogicFieldWithMinMonstersBeforeWave12(threshold:int):Boolean {
            recompute();
            for (var sid:String in _levelStats)
            {
                if (_inLogicByStrId[sid] == true && int(_levelStats[sid].MonstersBeforeWave12) >= threshold)
                {
                    return true;
                }
            }
            return false;
        }

        /** True if any in-logic field has MarkedMonsterCount >= threshold.
         *  Like MonstersBeforeWave12, this is a simulator-derived expected
         *  value (marked = monsters with 1 attribute, per buffPower). */
        public function hasInLogicFieldWithMarkedMonsterCount(threshold:int):Boolean {
            recompute();
            for (var sid:String in _levelStats)
            {
                if (_inLogicByStrId[sid] == true && int(_levelStats[sid].MarkedMonsterCount) >= threshold)
                {
                    return true;
                }
            }
            return false;
        }

        /**
         * Returns [text, color] line pairs describing why this stage isn't
         * in logic. Used by WizStashes. Lines cover unmet counter
         * requirements (talismanRow:N etc.) — "Requires N matching rows".
         * Field_<sid> prereq status lives in getFieldPrereqLine so callers
         * can render the green "Requirement met" banner independently of
         * overall in-logic state. Returns empty array when stage has no
         * rules or no unmet counter requirements.
         */
        public function getBlockingTierSkillLines(strId:String):Array {
            if (_stageRequirements == null) return [];
            var reqs:Array = _stageRequirements[strId] as Array;
            if (reqs == null || reqs.length == 0) return [];

            // Flatten DNF (outer-OR over inner-AND groups) into the union of
            // entries across all groups for tooltip display. Loses precision
            // for complex multi-group cases but matches the simpler "what
            // are you missing" intent. Backward compat: a flat list is its
            // own union.
            var groups:Array;
            if (reqs[0] is Array) {
                groups = reqs;
            } else {
                groups = [reqs];
            }
            var flat:Array = [];
            var seen:Object = {};
            for each (var group:Array in groups) {
                if (group == null) continue;
                for each (var entry:String in group) {
                    if (entry == null || seen[entry]) continue;
                    seen[entry] = true;
                    flat.push(entry);
                }
            }

            var lines:Array = [];

            // Counter requirements that aren't met — one line each.
            for each (var creq:String in flat) {
                if (creq == null || creq.indexOf("Field_") == 0) continue;
                if (_evalCounterReq(creq)) continue;
                var colon:int = creq.indexOf(":");
                if (colon < 0) continue;
                var name:String = creq.substring(0, colon);
                var n:int = int(_trimStr(creq.substring(colon + 1)));
                if (name == "talismanRow") {
                    lines.push(["Requires " + n + " matching talisman row" + (n != 1 ? "s" : "")
                                + " (" + _countCompleteTalismanRows() + "/" + n + ")", 0x888888]);
                } else if (name == "talismanColumn") {
                    lines.push(["Requires " + n + " matching talisman column" + (n != 1 ? "s" : "")
                                + " (" + _countCompleteTalismanColumns() + "/" + n + ")", 0x888888]);
                } else if (name == "skillPoints") {
                    lines.push(["Requires " + n + " skill points (" + _countSkillPoints() + "/" + n + ")", 0x888888]);
                }
            }
            return lines;
        }

        /**
         * Returns a single [text, color] line summarising this stage's
         * Field_<sid> prereq status, or null when no Field_ prereqs exist
         * (or the seed uses progressive field-token granularity, where the
         * Field_ chain is artificial — see _requirementsGateMet).
         *
         * Green "Requirement met: X / Y" — listed prereqs are satisfied
         * (free or reachable via the gate's recursive _stageReachable check).
         * Red "Requires field X / Y / Z beaten" — none of the OR alternatives
         * are satisfied yet.
         *
         * Beating a prereq OUT of logic does NOT count as satisfied: the
         * gate still rejects it (its own chain is broken), so we'd lie to
         * the player by showing green. Matches the gate semantics in
         * _requirementsGateMet.
         */
        public function getFieldPrereqLine(strId:String):Array {
            if (_stageRequirements == null) return null;
            if (_isFieldTokenProgressive()) return null;
            // Free stages (the seed's starter and the W1-W4 tutorials) are
            // always reachable regardless of any Field_<sid> prereqs listed
            // in the stage data — the prereq line would be misleading there.
            if (_freeStages[strId] == true) return null;
            var reqs:Array = _stageRequirements[strId] as Array;
            if (reqs == null || reqs.length == 0) return null;

            var groups:Array;
            if (reqs[0] is Array) {
                groups = reqs;
            } else {
                groups = [reqs];
            }
            var seen:Object = {};
            var metFields:Array = [];
            var missingFields:Array = [];
            for each (var group:Array in groups) {
                if (group == null) continue;
                for each (var entry:String in group) {
                    if (entry == null || entry.indexOf("Field_") != 0) continue;
                    var sid:String = entry.substr(6);
                    if (seen[sid]) continue;
                    seen[sid] = true;
                    if (_freeStages[sid] == true || _stageReachable(sid)) {
                        metFields.push(sid);
                    } else {
                        missingFields.push(sid);
                    }
                }
            }
            if (metFields.length > 0) {
                return ["Requirement met: " + metFields.join(" / "), 0x44FF44];
            }
            if (missingFields.length > 0) {
                return ["Requires field " + missingFields.join(" / ") + " beaten", 0xFF4444];
            }
            return null;
        }

        /**
         * "Got key (X)" / "Needs key (X)" suffix for the Stash line.
         * Stashes always require a key so this always returns a label —
         * granularity-aware so the player knows which item it points at:
         *   per_tile(_progressive)   → "key (W)"        (g==1/2)
         *   off / global             → "key" (no suffix)
         */
        public function getStashKeyLabel(strId:String):String {
            var verb:String = (AV.sessionData != null
                    && AV.sessionData.isStashUnlocked(strId)) ? "Got" : "Needs";
            var opts:* = AV.serverData != null ? AV.serverData.serverOptions : null;
            if (opts == null) return verb + " key";
            var g:int = int(opts.stashKeyGranularity);
            if (g == 1 || g == 2) {
                if (strId == null || strId.length == 0) return verb + " key";
                return verb + " key (" + strId.charAt(0) + ")";
            }
            // 0 (off), 5 (global) — no extra suffix needed.
            return verb + " key";
        }

        /**
         * Returns skill names required for this stage's Journey that
         * the player has not yet collected.
         */
        public function getMissingStageSkills(strId:String):Array {
            if (_stageSkills == null) return [];
            var required:Array = _stageSkills[strId] as Array;
            if (required == null || required.length == 0) return [];

            var pouchMode:int = _pouchMode();
            var missing:Array = [];
            for each (var skillName:String in required) {
                var lower:String = skillName.toLowerCase().split(" ").join("");
                if (lower.indexOf("gemskills:") == 0) {
                    if (pouchMode != 0)
                        continue; // pouches replace the gem-skill gate
                    var need:int = int(skillName.split(":")[1]);
                    var have:int = int(AV.sessionData.skillCountByCategory["gems"]);
                    if (have < need) missing.push(need + " gem skills (" + have + "/" + need + ")");
                    continue;
                }
                if (lower.indexOf("gempouch:") == 0) {
                    if (pouchMode == 0)
                        continue; // gating off
                    var pouchPrefix:String = skillName.split(":")[1];
                    if (pouchPrefix == null)
                        continue;
                    pouchPrefix = _trimStr(pouchPrefix);
                    if (!AV.sessionData.hasPouchForPrefix(pouchPrefix))
                        missing.push("Gempouch (" + pouchPrefix + ")");
                    continue;
                }
                var idx:int = SessionData.SKILL_NAMES.indexOf(skillName);
                if (idx >= 0 && !AV.sessionData.hasItem(700 + idx)) missing.push(skillName);
            }
            return missing;
        }

        /** Player-facing labels for every item-based blocker on a field besides its token and its vanilla parent, e.g. ["Gempouch (L)", "Beam, Bolt, Barrage, Freeze skills"] or ["Traps skill"].
         *  Covers the WIZLOCK gate (getMissingStageSkills) and the non-Field requirement clauses (L5 needs the four spell skills, P5 needs Traps).
         *  Requirements are DNF, so only the AND-group closest to passing is reported; nothing is reported when any group already passes.
         *  Empty when nothing item-based is missing. */
        public function getMissingStageItems(strId:String):Array {
            var skills:Array = [];
            var others:Array = [];
            for each (var wiz:String in getMissingStageSkills(strId)) {
                if (SessionData.SKILL_NAMES.indexOf(wiz) >= 0)
                    skills.push(wiz);
                else
                    others.push(wiz);
            }

            for each (var req:String in _closestFailingRequirementGroup(strId)) {
                var skillName:String = _skillNameForToken(req);
                if (skillName != null) {
                    if (skills.indexOf(skillName) < 0)
                        skills.push(skillName);
                    continue;
                }
                if (req.indexOf("Field_") == 0) {
                    others.push("Field " + req.substr(6));
                    continue;
                }
                var desc:String = (_logicEvaluator != null) ? _logicEvaluator.describeRequirement(req) : null;
                if (desc != null && desc.indexOf("Requires ") == 0)
                    desc = desc.substr(9);
                others.push(desc != null ? desc : req);
            }

            var labels:Array = [];
            if (skills.length > 0)
                labels.push(skills.join(", ") + (skills.length == 1 ? " skill" : " skills"));
            return labels.concat(others);
        }

        /** The unmet tokens of the stage's requirement AND-group with the fewest unmet tokens, using the same per-token checks as _requirementsGateMet.
         *  Empty when the stage has no requirements or any group already passes. */
        private function _closestFailingRequirementGroup(strId:String):Array {
            var reqs:Array = _stageRequirements != null ? (_stageRequirements[strId] as Array) : null;
            if (reqs == null || reqs.length == 0)
                return [];
            var groups:Array = (reqs[0] is Array) ? reqs : [reqs];
            var ftProgressive:Boolean = _isFieldTokenProgressive();
            var best:Array = null;
            for each (var group:Array in groups) {
                if (group == null)
                    continue;
                var failing:Array = [];
                for each (var req:String in group) {
                    if (req == null)
                        continue;
                    var ok:Boolean;
                    if (req.indexOf("Field_") == 0)
                        ok = ftProgressive || _stageReachable(req.substr(6));
                    else
                        ok = (_logicEvaluator != null) ? _logicEvaluator.evaluateRequirement(req) : _evalCounterReq(req);
                    if (!ok)
                        failing.push(req);
                }
                if (failing.length == 0)
                    return [];
                if (best == null || failing.length < best.length)
                    best = failing;
            }
            return (best != null) ? best : [];
        }

        /** "sTraps" -> "Traps", "sSeekerSense" -> "Seeker Sense"; null when the token isn't a skill token. */
        private static function _skillNameForToken(req:String):String {
            if (req == null || req.length < 2 || req.charAt(0) != "s")
                return null;
            for each (var name:String in SessionData.SKILL_NAMES) {
                if ("s" + name.split(" ").join("") == req)
                    return name;
            }
            return null;
        }

        // -----------------------------------------------------------------------
        // Recompute

        /**
         * Recompute which stages are in logic. Self-guarding on the dirty flag
         * only: the whole result (in-logic set AND derived WL) is a pure
         * function of collected AP items, so nothing changes until an item
         * arrives and markDirty() fires. Callers may invoke it freely each
         * frame — it's a no-op until then. (The old live-wizard-level staleness
         * check is gone: derived WL no longer reads the player's in-game level
         * or which fields they actually finished.)
         *
         * Gating mirrors the apworld (rules.set_rules vanilla parent block):
         * field-in-logic = HARD gate AND parent gate.
         *   HARD: own field token + WIZLOCK skills + prereq chain (_stageReachable).
         *   PARENT: fieldParents[str_id] is itself in logic, folded INTO
         *         _stageReachable (recursive + memoised), matching the
         *         apworld's state.has("<parent> Cleared") — the Cleared event is
         *         collectable exactly when the parent is clearable in logic.
         * The derived WL (achievement floors only) is computed once from the
         * final in-logic set, matching the apworld's _xp_of over the Cleared
         * events.
         */
        public function recompute():void {
            if (!_dirty) return;
            // Re-entrant call (a stage requirement routed back here): don't
            // restart the loop — serve the in-progress set as-is.
            if (_computing) return;
            _computing = true;

            // HARD + parent gate + floor: token + WIZLOCK + vanilla parent +
            // fields-beaten floor + prereq chain, recursive + memoised into
            // _inLogicByStrId (see _stageReachable). Free stages short-circuit
            // true. The floor depends on how many fields are in logic, so
            // repeat passes with the previous pass's count until it stops
            // growing (monotone; mirrors the apworld's Cleared-event sweep).
            // Without any floors one pass is exact.
            var hasFloors:Boolean = _hasFloors();
            _floorCount = 0;
            var guard:int = 0;
            while (true) {
                _inLogicByStrId = {};
                if (GV.stageCollection != null && GV.stageCollection.stageMetas != null) {
                    for each (var meta:* in GV.stageCollection.stageMetas) {
                        if (meta != null && meta.strId != null)
                            _stageReachable(String(meta.strId));
                    }
                }
                for (var freeSid:String in _freeStages)
                    _inLogicByStrId[freeSid] = true;
                if (!hasFloors)
                    break;
                var n:int = 0;
                for (var cSid:String in _inLogicByStrId) {
                    if (_inLogicByStrId[cSid] === true)
                        n++;
                }
                if (n <= _floorCount || ++guard > 200)
                    break;
                _floorCount = n;
            }

            _derivedWl = _deriveWlFromInLogic();
            _computing = false;
            _dirty = false;
            AV.sessionData.fieldsInLogic = _inLogicByStrId;
        }

        /** Run the four-clause stage gate for one stage.
         *  Memoised on `_inLogicByStrId`: undefined = not yet evaluated;
         *  false (set BEFORE recursing into requirements) doubles as cycle
         *  guard; true = confirmed reachable. Mirrors apworld
         *  _can_clear_stage_cached (rules.py:653) so a Field_<sid> prereq
         *  is only satisfied when <sid>'s full chain back to the starter
         *  holds, not just when the player happens to hold its token. */
        private function _stageReachable(strId:String):Boolean {
            if (_inLogicByStrId[strId] !== undefined)
                return _inLogicByStrId[strId];

            // Free stage = the chosen starting stage. Mirrors apworld
            // set_rules, which skips the requirements + token gate for the
            // start (Menu connects directly to it).
            if (_freeStages[strId] == true) {
                _inLogicByStrId[strId] = true;
                return true;
            }
            // Clause 1: own Field Token required.
            var tokens:Object = AV.sessionData.tokensByStrId;
            if (tokens == null || tokens[strId] != true) {
                _inLogicByStrId[strId] = false;
                return false;
            }
            // Clause 2: WIZLOCK skill gate.
            if (!_skillGateMet(strId)) {
                _inLogicByStrId[strId] = false;
                return false;
            }
            // Pre-mark false before recursing (parent / requirements) — this is
            // the cycle guard. The vanilla tree is acyclic by construction, but
            // a broken edit would otherwise loop forever.
            _inLogicByStrId[strId] = false;
            // Clause 2.5: vanilla parent gate — the parent must itself be in
            // logic (whole ancestor chain), mirroring the apworld's
            // state.has("<parent> Cleared"). Folded in HERE (not as a
            // post-overlay) so a Field_<sid> prereq is only satisfied when <sid>
            // passes its parent gate too — mirrors apworld folding the gate into
            // _STAGE_CLEAR_RULES.
            var parent:String = _fieldParent(strId);
            if (parent != null && !_stageReachable(parent))
                return false;
            // Clause 3.5: per-tile fields-beaten floor, against this pass's
            // count (see recompute). Mirrors the apworld folding
            // `_fields_beaten >= N` into the entrance / _STAGE_CLEAR_RULES.
            if (fieldBeatenFloor(strId) > _floorCount)
                return false;
            var ok:Boolean = _requirementsGateMet(strId);
            _inLogicByStrId[strId] = ok;
            return ok;
        }

        /**
         * Evaluate stageRequirements[strId] in DNF: outer-OR of inner
         * AND-groups. The stage passes if any one AND-group passes; an
         * AND-group passes when every entry inside it does. Within a group:
         *   - Field_<sid>: <sid> itself in logic (recursive _stageReachable
         *     — chain back to the starter must hold, not just token held).
         *     Skipped under progressive field-token granularity (chain is
         *     artificial; see _strip_field_prereqs in apworld rules.py).
         *   - skill / trait / element / counter tokens (sBeam, tHaste,
         *     talismanRow:N, ...): delegated to LogicEvaluator.evaluateRequirement
         *     so the prefix maps live in one place. L5 and P5 are currently
         *     the only stages with non-Field clauses (sBeam/Bolt/Barrage/Freeze
         *     and sTraps respectively).
         * Empty / missing requirements pass automatically (used by the
         * starting stage upstream, plus W1-style stages from older data).
         *
         * Backward compat: a flat list of strings (no inner Arrays) is
         * treated as a single AND-group, matching apworld's
         * _normalize_requirements.
         */
        private function _requirementsGateMet(strId:String):Boolean {
            var reqs:Array = _stageRequirements != null
                ? (_stageRequirements[strId] as Array)
                : null;
            if (reqs == null || reqs.length == 0)
                return true;

            // Under progressive field-token granularity the Field_<sid>
            // chain is artificial — the Nth singleton token unlocks the
            // Nth stage in the seed's randomized order. Skip Field_ entries
            // (treat as auto-satisfied) but still enforce skill / trait /
            // counter clauses inside the same AND-group (L5 → all four
            // damage skills; P5 → Traps). Apworld does the same via
            // _strip_field_prereqs in rules.py.
            var ftProgressive:Boolean = _isFieldTokenProgressive();

            var groups:Array;
            if (reqs[0] is Array) {
                groups = reqs;
            } else {
                groups = [reqs];
            }

            for each (var group:Array in groups) {
                if (group == null) continue;
                var groupOk:Boolean = true;
                for each (var req:String in group) {
                    if (req == null) continue;
                    if (req.indexOf("Field_") == 0) {
                        if (ftProgressive) continue; // chain artificial under progressive
                        var sid:String = req.substr(6);
                        // Recursive: the prereq stage must itself be in logic
                        // (full chain back to starter), not just have its
                        // token. Free-stage / token / skill-gate checks live
                        // inside _stageReachable, with memoisation.
                        if (!_stageReachable(sid)) {
                            groupOk = false;
                            break;
                        }
                    } else {
                        // Delegate skill / trait / element / counter tokens
                        // to the shared resolver in LogicEvaluator (single
                        // source of truth for prefix maps). Fall back to the
                        // local counter handler if the evaluator isn't wired
                        // yet, so we never accidentally pass an unknown.
                        var ok:Boolean = (_logicEvaluator != null)
                            ? _logicEvaluator.evaluateRequirement(req)
                            : _evalCounterReq(req);
                        if (!ok) {
                            groupOk = false;
                            break;
                        }
                    }
                }
                if (groupOk) return true;
            }
            return false;
        }

        /**
         * Evaluate a single non-Field requirement string.
         * Currently handles talismanRow:N, talismanColumn:N, skillPoints:N.
         * Unknown/metadata strings return true (mirrors apworld _eval_req).
         */
        private function _evalCounterReq(req:String):Boolean {
            var colon:int = req.indexOf(":");
            if (colon < 0) return true;
            var name:String = req.substring(0, colon);
            var n:int = int(_trimStr(req.substring(colon + 1)));
            if (name == "talismanRow")
                return _countCompleteTalismanRows() >= n;
            if (name == "talismanColumn")
                return _countCompleteTalismanColumns() >= n;
            if (name == "skillPoints")
                return _countSkillPoints() >= n;
            return true; // unknown counter — don't block
        }

        private function _countCompleteTalismanRows():int {
            return _countCompleteSets(_matchingTalismans != null
                ? _matchingTalismans.rows as Array : null);
        }

        private function _countCompleteTalismanColumns():int {
            return _countCompleteSets(_matchingTalismans != null
                ? _matchingTalismans.columns as Array : null);
        }

        private function _countCompleteSets(sets:Array):int {
            if (sets == null) return 0;
            var n:int = 0;
            for each (var set:Array in sets) {
                if (set == null) continue;
                var ok:Boolean = true;
                for each (var apId:* in set) {
                    if (!AV.sessionData.hasItem(int(apId))) { ok = false; break; }
                }
                if (ok) n++;
            }
            return n;
        }

        /** Sum SP across collected SP items (1700-1703: 3 fixed bundle tiers
         *  + the single Skillpoint; per-item SP value comes from slot_data via
         *  ServerOptions.spBundleValues). Items stack — same apId can arrive
         *  multiple times, so multiply value by per-apId count. */
        private function _countSkillPoints():int {
            var total:int = 0;
            if (AV.serverData == null || AV.serverData.serverOptions == null)
                return 0;
            var opts:* = AV.serverData.serverOptions;
            for (var apId:int = 1700; apId <= 1703; apId++) {
                var count:int = AV.sessionData.getItemCount(apId);
                if (count > 0)
                    total += count * opts.getSpBundleValue(apId);
            }
            return total;
        }

        private static function _trimStr(s:String):String {
            if (s == null) return "";
            return s.replace(/^\s+|\s+$/g, "");
        }

        /**
         * True if this stage's wizard stash is reachable: stage in logic
         * (same gate as Journey) AND the wizard stash key is held.
         * Mirrors apworld rules: stash shares the stage's per-stage gate
         * plus the per-stage Wizard Stash Key item.
         */
        public function isStashGateMet(strId:String):Boolean {
            // Stash shares the stage's clearability gate (in logic)...
            if (!canCompleteStage(strId)) return false;
            // ...AND requires the per-stage Wizard Stash Key item, exactly like
            // the apworld's stash access rule (state.has(stash_key)). The only
            // exception is stash_key_granularity == OFF, where the apworld uses
            // an always-true key check — then no key is needed.
            var opts:* = AV.serverData != null ? AV.serverData.serverOptions : null;
            var g:int = (opts != null) ? int(opts.stashKeyGranularity) : 0;
            if (g == 0) return true; // OFF — stashes need no key
            return AV.sessionData != null && AV.sessionData.isStashUnlocked(strId);
        }

        // -----------------------------------------------------------------------
        // Private helpers

        private function _skillGateMet(strId:String):Boolean {
            if (_stageSkills == null) return true;
            var required:Array = _stageSkills[strId] as Array;
            if (required == null || required.length == 0) return true;
            var pouchMode:int = _pouchMode();
            // Free stage (the seed's starter) without its Gempouch yet: the
            // player has Hollow Gems available — any WIZLOCK skill listed for
            // the stage can be brute-forced through. Treat as met so Journey,
            // elements, and monsters on the starter all show in logic until
            // the pouch arrives and normal rules take over.
            if (_freeStages[strId] == true && pouchMode != 0
                    && strId != null && strId.length > 0
                    && !AV.sessionData.hasPouchForPrefix(strId.charAt(0))) {
                return true;
            }
            for each (var skillName:String in required) {
                var lower:String = skillName.toLowerCase().split(" ").join("");
                if (lower.indexOf("gemskills:") == 0) {
                    if (pouchMode != 0)
                        continue; // pouches replace the gem-skill gate
                    var need:int = int(skillName.split(":")[1]);
                    if (int(AV.sessionData.skillCountByCategory["gems"]) < need) return false;
                    continue;
                }
                if (lower.indexOf("gempouch:") == 0) {
                    if (pouchMode == 0)
                        continue; // gating off — pouch is no-op
                    var pouchPrefix:String = skillName.split(":")[1];
                    if (pouchPrefix == null)
                        continue;
                    pouchPrefix = _trimStr(pouchPrefix);
                    if (!AV.sessionData.hasPouchForPrefix(pouchPrefix)) return false;
                    continue;
                }
                var idx:int = SessionData.SKILL_NAMES.indexOf(skillName);
                if (idx < 0) continue; // unknown name — don't block
                if (!AV.sessionData.hasItem(700 + idx)) return false;
            }
            return true;
        }

        /** Fields-beaten floor for a stage from slot_data field_beaten_floors (0 = none: starter group, ungated tile, or pre-Connected). */
        public function fieldBeatenFloor(strId:String):int {
            if (AV.serverData == null || AV.serverData.serverOptions == null)
                return 0;
            var floors:Object = AV.serverData.serverOptions.fieldBeatenFloors;
            if (floors == null || strId == null)
                return 0;
            var v:* = floors[strId];
            return (v != null) ? int(v) : 0;
        }

        private function _hasFloors():Boolean {
            if (AV.serverData == null || AV.serverData.serverOptions == null)
                return false;
            var floors:Object = AV.serverData.serverOptions.fieldBeatenFloors;
            if (floors == null)
                return false;
            for (var k:String in floors) {
                if (int(floors[k]) > 0)
                    return true;
            }
            return false;
        }

        // Vanilla parent of a stage: the field that must be in logic before it
        // enters logic. Ships in slot_data (field_parents) via
        // ServerOptions.fieldParents. null (starter group / root / unknown)
        // means no parent gate.
        private function _fieldParent(strId:String):String {
            if (AV.serverData == null || AV.serverData.serverOptions == null)
                return null;
            var parents:Object = AV.serverData.serverOptions.fieldParents;
            if (parents == null)
                return null;
            var p:* = parents[strId];
            return (p != null) ? String(p) : null;
        }

        // Active gem-pouch granularity:
        //   0=off, 1=per_tile, 2=per_tile_progressive, 5=global
        // Read from slot_data via ServerOptions; returns 0 if not set.
        private function _pouchMode():int {
            if (AV.serverData == null || AV.serverData.serverOptions == null)
                return 0;
            return int(AV.serverData.serverOptions.gemPouchGranularity);
        }

        // True when field_token_granularity is one of the progressive variants (per_stage_progressive=1, per_tile_progressive=3). In those modes the Nth copy of the singleton progressive item unlocks the Nth tile/stage in the seed's randomized order, so the token count IS the prereq chain — vanilla GCFW Field_<sid> chains from rulesdata_levels become artificial and must be ignored.
        private function _isFieldTokenProgressive():Boolean {
            if (AV.serverData == null || AV.serverData.serverOptions == null)
                return false;
            var g:int = int(AV.serverData.serverOptions.fieldTokenGranularity);
            return g == 1 || g == 3;
        }

        // True iff the player has beaten this stage in vanilla Journey mode at
        // least once. XP > 0 means the stage was cleared
        // (0 = available/unlocked-not-cleared, -1 = locked).
        private function _isFieldBeatenJourney(strId:String):Boolean {
            if (GV.ppd == null || GV.stageCollection == null) return false;
            var stageId:int = GV.getFieldId(strId);
            if (stageId < 0) return false;
            var arr:Array = GV.ppd.stageHighestXpsJourney;
            if (arr == null || stageId >= arr.length) return false;
            var entry:* = arr[stageId];
            if (entry == null) return false;
            return entry.g() > 0;
        }

    }
}
