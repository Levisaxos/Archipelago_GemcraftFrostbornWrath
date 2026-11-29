package tracker {
    import Bezel.Logger;
    import com.giab.games.gcfw.GV;
    import data.AV;
    import data.EmbeddedData;

    /**
     * Determines which achievements are currently in-logic (reachable with the
     * player's collected items).  Extracted from AchievementUnlocker so the
     * in-logic computation is separate from achievement detection/sending.
     *
     * Delegates individual requirement evaluation to LogicEvaluator.
     * After recompute, writes the result set to AV.sessionData.achievementsInLogic
     * so AchievementPanelPatcher can read it without holding a reference here.
     *
     * Dirty-flag approach: markDirty() on item received, lazy recompute on
     * getInLogicAchApIds().
     */
    public class AchievementLogicEvaluator {

        private
        var _logger: Logger;
        private
        var _modName: String;

        private
        var _achievementData: Object = {}; // name -> { apId, requirements, ... }
        private
        var _elementStages: Object = {}; // element name -> Array<String>
        private
        var _levelStats: Object = {}; // strId -> monster stat data
        private
        var _fieldEvaluator: FieldLogicEvaluator;
        private
        var _logicEvaluator: LogicEvaluator;

        private
        var _dirty: Boolean = true;
        private
        var _lastFields: int = -1; // fields in logic at last recompute (for staleness)
        private
        var _stagesWithAch: Object = null; // strId -> true: some missing in-logic achievement is field-specific there. Null = rebuild.

        public
        function AchievementLogicEvaluator(logger: Logger, modName: String) {
            _logger = logger;
            _modName = modName;
        }

        // -----------------------------------------------------------------------
        // Setup

        /**
         * Load achievement_logic.json from embedded resources.
         * Call once from ArchipelagoMod.bind().
         */
        public
        function loadData(): void {
            try {
                var json: String = EmbeddedData.getAchievementLogicJSON();
                if (!json || json.length == 0) {
                    _logger.log(_modName, "AchievementLogicEvaluator.loadData: JSON empty");
                    return;
                }
                var parsed: Object = JSON.parse(json);
                if (parsed) {
                    _achievementData = parsed.achievements || parsed;
                    _elementStages = parsed.element_stages || {};
                    _levelStats = parsed.levelStats || {};
                    if (_fieldEvaluator != null) {
                        _fieldEvaluator.setLevelStats(_levelStats);
                    }
                    var count: int = 0;
                    for (var k: String in _achievementData) count++;
                    _logger.log(_modName, "AchievementLogicEvaluator.loadData: loaded " + count + " achievements");
                }
            } catch (e: Error) {
                _logger.log(_modName, "AchievementLogicEvaluator.loadData error: " + e.message);
            }
        }

        /**
         * Wire evaluator dependencies.  Call on AP connect (after FieldLogicEvaluator
         * is configured so elementStages can be forwarded to LogicEvaluator).
         */
        public
        function configure(fieldEvaluator: FieldLogicEvaluator,
            logicEvaluator: LogicEvaluator): void {
            _fieldEvaluator = fieldEvaluator;
            _logicEvaluator = logicEvaluator;
            _fieldEvaluator.setLevelStats(_levelStats);
            _logicEvaluator.configure(fieldEvaluator, _elementStages);
            _dirty = true;
        }

        public
        function markDirty(): void {
            _dirty = true;
            _stagesWithAch = null;
        }

        // -----------------------------------------------------------------------
        // Queries

        /**
         * Return apId->true for every achievement that is still missing and
         * whose requirements are currently met.  Triggers recompute if dirty.
         * Result is also written to AV.sessionData.achievementsInLogic.
         */
        public
        function getInLogicAchApIds(): Object {
            var fields: int = (_fieldEvaluator != null) ? _fieldEvaluator.countFieldsInLogic() : 0;
            if (_dirty || fields != _lastFields) _recompute();
            return AV.sessionData.achievementsInLogic;
        }

        /**
         * True when an achievement is design-excluded from the AP pool: flagged
         * `untrackable`, or flagged `grindy` while the grindy_achievements
         * option is off. Mirrors the matching clauses of apworld
         * _should_skip_achievement.
         */
        public static function isDesignExcluded(achData: Object): Boolean {
            if (achData == null) return true;
            if (achData.untrackable === true) return true;
            if (achData.grindy === true) {
                var opts: Object = (AV.serverData != null) ? AV.serverData.serverOptions : null;
                if (opts == null || !Boolean(opts.grindyAchievements)) return true;
            }
            // Trial / Endurance-only achievements are pruned at gen (apworld _should_skip_achievement), so they have no AP location either. The `modes` field the old filters read is not shipped in achievement_logic.json.
            if (_requiresMode(achData.requirements as Array))
                return true;
            return false;
        }

        private static function _requiresMode(reqs: Array): Boolean {
            if (reqs == null)
                return false;
            for each (var r: * in reqs) {
                if (r is Array) {
                    if (_requiresMode(r as Array))
                        return true;
                } else if (String(r) == "mTrial" || String(r) == "mEndurance") {
                    return true;
                }
            }
            return false;
        }

        /**
         * Return apId->true for every design-excluded achievement (see
         * isDesignExcluded): `untrackable` ones (RNG-dependent, hidden-mod-only,
         * or otherwise not gateable at gen time) and `grindy` ones while the
         * grindy_achievements option is off. They have no AP location. Depends
         * on slot_data, so call after the Connected packet.
         */
        public
        function getExcludedAchApIds(): Object {
            var result: Object = {};
            for (var achName: String in _achievementData) {
                var achData: Object = _achievementData[achName];
                if (!achData || !achData.apId) continue;
                if (isDesignExcluded(achData)) {
                    result[int(achData.apId)] = true;
                }
            }
            return result;
        }

        /**
         * Return apId->true for every achievement filtered out by the yaml
         * achievement_required_effort setting (effort exceeds the threshold).
         * Excludes design-excluded achievements (they are in getExcludedAchApIds).
         */
        public
        function getEffortExcludedAchApIds(): Object {
            var result: Object = {};
            if (AV.serverData == null || AV.serverData.serverOptions == null) return result;
            var effortHierarchy: Array = ["Trivial", "Minor", "Major", "Extreme"];
            var maxEffortStr: String = getMaxEffortLabel();
            for (var achName: String in _achievementData) {
                var achData: Object = _achievementData[achName];
                if (!achData || !achData.apId) continue;
                if (isDesignExcluded(achData)) continue;
                var modes: Array = achData.modes as Array;
                if (modes != null && modes.indexOf("journey") < 0) continue;
                var achEffort: String = achData.required_effort || "Trivial";
                if (effortHierarchy.indexOf(achEffort) > effortHierarchy.indexOf(maxEffortStr)) {
                    result[int(achData.apId)] = true;
                }
            }
            return result;
        }

        /** Returns the human-readable label for the current achievement_required_effort setting. */
        public
        function getMaxEffortLabel(): String {
            if (AV.serverData == null || AV.serverData.serverOptions == null) return "Trivial";
            var requiredEffort: int = AV.serverData.serverOptions.achievementRequiredEffort;
            var effortHierarchy: Array = ["Trivial", "Minor", "Major", "Extreme"];
            return (requiredEffort > 0 && requiredEffort <= 4) ?
                effortHierarchy[requiredEffort - 1] :
                "Trivial";
        }

        /** Field evaluator. Public for tooltip overlays. */
        public
        function get fieldEvaluator(): FieldLogicEvaluator {
            return _fieldEvaluator;
        }

        /** In-logic gate — mirrors the apworld achievement access rule:
         *    every requirement satisfiable, per the achievement's `field_need`.
         *    Each requirement set carries its `fieldsBeaten:N` progress floor.
         *  Runs the FULL requirement check (elements, counters, Field_ prereqs,
         *  skills, traits) via LogicEvaluator.evaluateRequirements, so "in logic"
         *  means the achievement is actually reachable with the player's current
         *  items — matching the apworld rule, which compiles ALL requirement
         *  tokens. (This replaces the old skill/trait-only gate, which turned the
         *  green dot on as soon as skills/traits + WL were met, even when an
         *  element/counter/field requirement was still unmet.) */
        public
        function isAchievementInLogic(achName: String, achData: Object): Boolean {
            if (!achData) return false;
            if (_fieldEvaluator == null) return true;
            if (_logicEvaluator != null
                    && !_logicEvaluator.evaluateRequirements(achData.requirements as Array,
                            String(achData.field_need)))
                return false;
            return true;
        }

        /**
         * Return apId->true for every AP achievement whose requirements are
         * currently met, regardless of whether it has been collected yet.
         * Applies the same mode and effort filters as getInLogicAchApIds().
         * Used for the visual green/red dot indicators on achievement icons.
         */
        public
        function getRequirementsMetApIds(): Object {
            var result: Object = {};
            if (_logicEvaluator == null || _achievementData == null) return result;

            var requiredEffort: int = (AV.serverData != null && AV.serverData.serverOptions != null) ?
                AV.serverData.serverOptions.achievementRequiredEffort : 0;
            var effortHierarchy: Array = ["Trivial", "Minor", "Major", "Extreme"];
            var maxEffortStr: String = (requiredEffort > 0 && requiredEffort <= 4) ?
                effortHierarchy[requiredEffort - 1] :
                "Trivial";

            try {
                for (var achName: String in _achievementData) {
                    var achData: Object = _achievementData[achName];
                    if (!achData || !achData.apId) continue;

                    if (isDesignExcluded(achData)) continue;

                    var modes: Array = achData.modes as Array;
                    if (modes != null && modes.indexOf("journey") < 0) continue;

                    var achEffort: String = achData.required_effort || "Trivial";
                    if (effortHierarchy.indexOf(achEffort) > effortHierarchy.indexOf(maxEffortStr)) continue;

                    if (isAchievementInLogic(achName, achData)) {
                        result[int(achData.apId)] = true;
                    }
                }
            } catch (e: Error) {
                _logger.log(_modName, "getRequirementsMetApIds error: " + e.message);
            }
            return result;
        }

        /**
         * Build the world-map field tooltip's achievement block for `strId`.
         * Returns { specific:Array, global:Array } where each element is
         * { name, description, apId }.  Draws from the same set behind the
         * panel's green dots (AV.sessionData.achievementNamesInLogic): missing,
         * in-logic, non-excluded.  "specific" = completable by playing THIS
         * field; "global" = field-independent, listed only when THIS field
         * meets its field_need (enter: token held, engage: + usable gems here,
         * beat: field in logic).  Only achievements that can be earned on this
         * field right now are returned; ones bound to OTHER fields, or globals
         * this field can't host yet, are omitted.
         */
        public
        function getFieldAchievements(strId: String): Object {
            var specific: Array = [];
            var global: Array = [];
            if (_logicEvaluator == null || strId == null || strId.length == 0)
                return { specific: specific, global: global };
            // Make sure achievementNamesInLogic is current before we read it.
            getInLogicAchApIds();
            var names: Array = AV.sessionData.achievementNamesInLogic as Array;
            if (names == null)
                return { specific: specific, global: global };
            for each (var achName: String in names) {
                var achData: Object = _achievementData[achName];
                if (achData == null)
                    continue;
                var need: String = String(achData.field_need);
                var cls: String = _logicEvaluator.classifyForStage(
                    achData.requirements as Array, strId, need);
                if (cls == "other")
                    continue;
                if (cls == "global" && !_logicEvaluator.stageMeetsFieldNeed(strId, need))
                    continue;
                var entry: Object = {
                    name: achName,
                    description: achData.description,
                    apId: int(achData.apId)
                };
                if (cls == "specific")
                    specific.push(entry);
                else
                    global.push(entry);
            }
            return { specific: specific, global: global };
        }

        /**
         * strId -> true for every stage where some missing, in-logic achievement can be earned now: field-specific ones on their qualifying fields, field-independent ones on every field that meets their field_need (enter: token held, engage: + usable gems, beat: in logic).
         * Same rule as the field popup's A:N list (getFieldAchievements), so a tile is "achievements here" exactly when that list is non-empty.  Backs the map tinter's yellow / purple states.
         * Cached until the next logic change (markDirty / recompute).
         */
        public
        function getStagesWithAchievements(): Object {
            getInLogicAchApIds(); // recomputes (and clears the cache) when stale
            if (_stagesWithAch != null)
                return _stagesWithAch;
            var out: Object = {};
            var names: Array = AV.sessionData.achievementNamesInLogic as Array;
            if (_logicEvaluator != null && names != null) {
                if (_fieldEvaluator != null) _fieldEvaluator.recompute();
                var needDone: Object = {}; // field_need -> true once its qualifying fields are in `out`
                for each (var achName: String in names) {
                    var achData: Object = _achievementData[achName];
                    if (achData == null) continue;
                    try {
                        var need: String = String(achData.field_need);
                        if (need != "enter" && need != "engage")
                            need = "beat";
                        var isGlobal: Boolean = _logicEvaluator.specificStagesFor(achData.requirements as Array, need, out);
                        if (isGlobal && needDone[need] !== true) {
                            needDone[need] = true;
                            _addStagesMeetingNeed(need, out);
                        }
                    } catch (e: Error) {
                        _logger.log(_modName, "getStagesWithAchievements error for '" + achName + "': " + e.message);
                    }
                }
            }
            _stagesWithAch = out;
            return out;
        }

        /** Mark every stage that meets `need` on its own (LogicEvaluator.stageMeetsFieldNeed). */
        private
        function _addStagesMeetingNeed(need: String, out: Object): void {
            if (GV.stageCollection == null || GV.stageCollection.stageMetas == null)
                return;
            for each (var meta: * in GV.stageCollection.stageMetas) {
                if (meta == null) continue;
                var sid: String = String(meta.strId);
                if (out[sid] !== true && _logicEvaluator.stageMeetsFieldNeed(sid, need))
                    out[sid] = true;
            }
        }

        /**
         * [text, color] lines for EVERY requirement of the achievement identified by apId, each marked met / not met (see LogicEvaluator.getRequirementStatusLines). Empty if not found.
         */
        public
        function getRequirementLines(apId: int): Array {
            if (_logicEvaluator == null) return [];
            for (var k: String in _achievementData) {
                var d: Object = _achievementData[k];
                if (d == null || int(d.apId) != apId) continue;
                return _logicEvaluator.getRequirementStatusLines(d.requirements as Array, String(d.field_need));
            }
            return [];
        }

        // -----------------------------------------------------------------------
        // Private

        private
        function _recompute(): void {
            var result: Object = {};
            var names: Array = [];
            _stagesWithAch = null;

            if (_logicEvaluator == null || _achievementData == null) {
                AV.sessionData.achievementsInLogic = result;
                AV.sessionData.achievementNamesInLogic = names;
                _dirty = false;
                return;
            }

            // Force field recompute first so AV.sessionData.fieldsInLogic is
            // current before we evaluate any same-stage-bound requirement.
            // LogicEvaluator._evaluateAndGroupBound (and a couple of other
            // gates) read fieldsInLogic directly without going through the
            // field evaluator's lazy gate, so if the field evaluator is
            // dirty when we start iterating, the first per-stage-bound ach
            // we hit will get a stale answer and cache it for the session.
            if (_fieldEvaluator != null) _fieldEvaluator.recompute();

            var missing: Object = AV.saveData.missingLocations;
            var requiredEffort: int = AV.serverData.serverOptions.achievementRequiredEffort;
            var effortHierarchy: Array = ["Trivial", "Minor", "Major", "Extreme"];
            var maxEffortStr: String = (requiredEffort > 0 && requiredEffort <= 4) ?
                effortHierarchy[requiredEffort - 1] :
                "Trivial";

            for (var achName: String in _achievementData) {
                var achData: Object = _achievementData[achName];
                if (!achData || !achData.apId) continue;

                var apId: int = int(achData.apId);

                // Untrackable / grindy-off achievements are design-excluded, never in logic
                if (isDesignExcluded(achData)) continue;

                // Journey-only check
                var modes: Array = achData.modes as Array;
                if (modes != null && modes.indexOf("journey") < 0) continue;

                // Effort filter
                var achEffort: String = achData.required_effort || "Trivial";
                if (effortHierarchy.indexOf(achEffort) > effortHierarchy.indexOf(maxEffortStr)) continue;

                if (missing[apId] == true && isAchievementInLogic(achName, achData)) {
                    result[apId] = true;
                    names.push(achName);
                }
            }

            names.sort(Array.CASEINSENSITIVE);
            AV.sessionData.achievementsInLogic = result;
            AV.sessionData.achievementNamesInLogic = names;
            _lastFields = (_fieldEvaluator != null) ? _fieldEvaluator.countFieldsInLogic() : 0;
            _dirty = false;
        }
    }
}
