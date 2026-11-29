package tracker {
    import Bezel.Logger;
    import com.giab.games.gcfw.GV;
    import flash.display.MovieClip;
    import flash.geom.ColorTransform;

    import data.AV;
    import net.ConnectionManager;
    import tracker.FieldLogicEvaluator;

    /**
     * Drives the existing McFieldToken completion-light MovieClips
     * (lightJourney / lightEndurance / lightTrial) to indicate Archipelago
     * tracker state.  We force each light onto its "lit" frame and apply a
     * ColorTransform so the in-game art (which already perfectly fits each
     * stage's hex shape and position) is reused.
     *
     * Per-stage state (aggregate across the 3 AP locations on the stage):
     *
     * "Achievements here" = some missing, in-logic achievement can be earned on this stage now, i.e. the field popup's A:N list is non-empty (AchievementLogicEvaluator.getStagesWithAchievements: field-specific ones on their fields, field-independent ones on every field meeting their field_need, so an "enter" achievement counts on a field you can enter but not beat yet).
     *
     *   all checks done, beaten, nothing here    → leave to game (vanilla "done" light)
     *   all checks done, beaten, achievements    → purple ("beaten, achievements left")
     *   every missing check reachable            → green ("everything left is doable")
     *   some reachable, some not                 → yellow ("something can be done")
     *   none reachable, stage still beatable     → purple ("beaten, nothing reachable but grind")
     *   none reachable, not beatable, achievements → yellow (achievements doable here)
     *   none reachable, nothing here             → red ("nothing can be done")
     *
     * Must be called every selector frame because adjustFieldTokens() will
     * gotoAndStop() the lights back to their blank frame, wiping our state.
     */
    public class StageTinter {

        private static const STATE_NONE:int    = 0; // leave to game
        private static const STATE_GREEN:int   = 1;
        private static const STATE_RED:int     = 2;
        private static const STATE_YELLOW:int  = 3;
        private static const STATE_PURPLE:int  = 4; // beaten / beatable, no AP check reachable, still worth playing (achievements)

        // Wizard-stash pip (wizStashMarker) state. Pip color is independent of
        // the main light state: it tracks the stash check specifically.
        private static const PIP_NONE:int   = 0; // leave to game (collected / no stash)
        private static const PIP_GREEN:int  = 1; // missing & reachable
        private static const PIP_RED:int    = 2; // missing & not reachable

        // Tints applied to the (forced-lit) light MCs.
        private static const CT_GREEN:ColorTransform =
            new ColorTransform(0.35, 1.20, 0.35, 1.0, 0, 60, 0, 0);
        private static const CT_RED:ColorTransform =
            new ColorTransform(1.20, 0.30, 0.30, 1.0, 60, 0, 0, 0);
        private static const CT_YELLOW:ColorTransform =
            new ColorTransform(0, 0, 0, 1.0, 255, 200, 0, 0);
        // Purple/violet (≈0xCC66FF) — distinct from red, yellow, green, and the
        // vanilla fieldType-derived "done" hues.
        private static const CT_PURPLE:ColorTransform =
            new ColorTransform(1.10, 0.40, 1.20, 1.0, 60, 0, 80, 0);
        private static const CT_IDENTITY:ColorTransform =
            new ColorTransform(1.0, 1.0, 1.0, 1.0, 0, 0, 0, 0);

        private var _logger:Logger;
        private var _modName:String;
        private var _cm:ConnectionManager;
        private var _evaluator:FieldLogicEvaluator;
        private var _achEval:AchievementLogicEvaluator;

        private var _enabled:Boolean = true;
        private var _loggedError:Boolean = false;

        public function StageTinter(logger:Logger, modName:String,
                                    cm:ConnectionManager, evaluator:FieldLogicEvaluator,
                                    achEval:AchievementLogicEvaluator = null) {
            _logger    = logger;
            _modName   = modName;
            _cm        = cm;
            _evaluator = evaluator;
            _achEval   = achEval;
        }

        public function set enabled(v:Boolean):void { _enabled = v; }
        public function get enabled():Boolean { return _enabled; }

        /**
         * Clear all tints from every field-token light + stash pip, regardless
         * of connection state. Used on AP-mode deactivation so a subsequent
         * standalone session sees the vanilla un-tinted lights.
         *
         * apply()'s !isConnected branch normally handles this, but only while
         * the per-frame selector loop is running. Once the mod is deactivated
         * apply() never gets called again, so we need an explicit teardown.
         */
        public function reset():void {
            try {
                if (GV.selectorCore == null) return;
                var mc:* = GV.selectorCore.mc;
                if (mc == null) return;
                var cnt:* = mc.cntFieldTokens;
                if (cnt == null) return;
                for (var i:int = 0; i < cnt.numChildren; i++) {
                    var tok:* = cnt.getChildAt(i);
                    if (tok != null) {
                        paint(tok, STATE_NONE);
                        paintPip(tok, PIP_NONE);
                    }
                }
            } catch (err:Error) {
                _logger.log(_modName, "StageTinter.reset error: " + err.message);
            }
        }

        /** Called every selector frame with GV.selectorCore.mc. */
        public function apply(mc:*):void {
            if (!_enabled || mc == null || _cm == null || _evaluator == null) return;

            var cnt:* = mc.cntFieldTokens;

            if (!_cm.isConnected) {
                // Reset any tints left from a previous AP session.
                if (cnt != null) {
                    for (var j:int = 0; j < cnt.numChildren; j++) {
                        var tok2:* = cnt.getChildAt(j);
                        if (tok2 != null) {
                            paint(tok2, STATE_NONE);
                            paintPip(tok2, PIP_NONE);
                        }
                    }
                }
                return;
            }
            if (cnt == null) return;

            try {
                var metas:Array = (GV.stageCollection != null)
                    ? GV.stageCollection.stageMetas : null;
                if (metas == null) return;

                var missing:Object = AV.saveData.missingLocations;
                var locIds:Object  = ConnectionManager.stageLocIds;
                // Cached in the evaluator until the next logic change, so this is a lookup per frame.
                var achStages:Object = (_achEval != null) ? _achEval.getStagesWithAchievements() : null;

                for (var i:int = 0; i < cnt.numChildren; i++) {
                    var tok:* = cnt.getChildAt(i);
                    if (tok == null) continue;
                    var sid:int = int(tok.id);
                    if (sid < 0 || sid >= metas.length) continue;
                    var meta:* = metas[sid];
                    if (meta == null) continue;
                    var strId:String = String(meta.strId);

                    var base:int = int(locIds[strId]);
                    if (base <= 0) continue;

                    var journeyMissing:Boolean = missing[base] == true;
                    var stashMissing:Boolean   = missing[base + 399] == true;
                    var missingCount:int = 0;
                    if (journeyMissing) missingCount++;
                    if (stashMissing)   missingCount++;

                    // Per-check reachability: probe each missing location
                    // independently so we can tell "all reachable" from "mixed".
                    var journeyReachable:Boolean = journeyMissing &&
                        _evaluator.stageHasInLogicMissing(strId, true, false);
                    var stashReachable:Boolean   = stashMissing &&
                        _evaluator.stageHasInLogicMissing(strId, false, true);
                    var reachableCount:int = 0;
                    if (journeyReachable) reachableCount++;
                    if (stashReachable)   reachableCount++;

                    var achHere:Boolean = achStages != null && achStages[strId] === true;

                    var desired:int;
                    if (missingCount == 0) {
                        // No AP checks left on this stage. Vanilla draws a
                        // "completed" light only after the player actually
                        // beats it (stageHighestXpsJourney > 0). If AP says
                        // the checks are gone but the player hasn't beaten
                        // the stage yet (e.g. seed re-rolled, manually
                        // released, or released as a goal-complete check),
                        // fall through to a logic-state tint so the
                        // selector still indicates reachability instead of
                        // looking blank.
                        var beaten:Boolean = GV.ppd != null
                            && meta.id < GV.ppd.stageHighestXpsJourney.length
                            && GV.ppd.stageHighestXpsJourney[meta.id].g() > 0;
                        if (beaten) {
                            desired = achHere ? STATE_PURPLE : STATE_NONE;
                        } else if (_evaluator.canCompleteStage(strId)) {
                            desired = STATE_GREEN;
                        } else {
                            desired = achHere ? STATE_YELLOW : STATE_RED;
                        }
                    } else if (reachableCount == 0) {
                        // No missing check is reachable. Beatable → purple
                        // (play it for achievements); not beatable but an
                        // achievement is doable here → yellow; else red.
                        if (_evaluator.canCompleteStage(strId))
                            desired = STATE_PURPLE;
                        else
                            desired = achHere ? STATE_YELLOW : STATE_RED;
                    } else if (reachableCount == missingCount) {
                        // Every missing check is reachable.
                        desired = STATE_GREEN;
                    } else {
                        // Some reachable, some not.
                        desired = STATE_YELLOW;
                    }

                    paint(tok, desired);

                    // Pip color is independent of the per-stage state: it
                    // reflects only whether the stash check is missing &
                    // reachable. Untouched if the stash is done or absent.
                    var pip:int;
                    if (!stashMissing) {
                        pip = PIP_NONE;
                    } else if (_evaluator.isStashGateMet(strId)) {
                        pip = PIP_GREEN;
                    } else {
                        pip = PIP_RED;
                    }
                    paintPip(tok, pip);
                }
            } catch (err:Error) {
                if (!_loggedError) {
                    _logger.log(_modName, "StageTinter.apply error: " + err.message);
                    _loggedError = true;
                }
            }
        }

        private function paint(tok:*, state:int):void {
            var jl:MovieClip = tok.lightJourney   as MovieClip;
            var el:MovieClip = tok.lightEndurance as MovieClip;
            var tl:MovieClip = tok.lightTrial     as MovieClip;

            if (state == STATE_NONE) {
                // Leave to game — but reset any tint we may have applied
                // before, otherwise a previously-tinted light keeps its color.
                resetLight(jl);
                resetLight(el);
                resetLight(tl);
                return;
            }

            var ct:ColorTransform;
            if      (state == STATE_GREEN)  ct = CT_GREEN;
            else if (state == STATE_RED)    ct = CT_RED;
            else if (state == STATE_PURPLE) ct = CT_PURPLE;
            else                            ct = CT_YELLOW;

            // Lit-frame formula taken from SelectorRenderer.adjustFieldTokens():
            //   journey   = fieldType * 3 + 2
            //   endurance = fieldType * 3 + 3
            //   trial     = fieldType * 3 + 4
            var fieldType:int = int(tok.fieldType);
            litLight(jl, fieldType * 3 + 2, ct);
            // Endurance / Trial aren't AP locations yet — leave them alone.
            resetLight(el);
            resetLight(tl);
        }

        private function litLight(light:MovieClip, frame:int, ct:ColorTransform):void {
            if (light == null) return;
            if (frame < 1) frame = 1;
            if (frame > light.totalFrames) frame = light.totalFrames;
            if (light.currentFrame != frame) {
                light.gotoAndStop(frame);
            }
            light.transform.colorTransform = ct;
        }

        private function resetLight(light:MovieClip):void {
            if (light == null) return;
            light.transform.colorTransform = CT_IDENTITY;
        }

        /** Tints the wizStashMarker pip without disturbing its frame
         *  (the vanilla SelectorCore drives closed/open/collected art via
         *  gotoAndStop on this same MC, so we leave that alone). */
        private function paintPip(tok:*, pipState:int):void {
            var pip:MovieClip = tok.wizStashMarker as MovieClip;
            if (pip == null) return;

            if (pipState == PIP_GREEN) {
                pip.transform.colorTransform = CT_GREEN;
            } else if (pipState == PIP_RED) {
                pip.transform.colorTransform = CT_RED;
            } else {
                pip.transform.colorTransform = CT_IDENTITY;
            }
        }
    }
}
