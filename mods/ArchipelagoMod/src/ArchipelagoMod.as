package {
    import flash.display.MovieClip;
    import flash.display.Stage;
    import flash.events.Event;
    import flash.events.KeyboardEvent;

    import Bezel.Bezel;
    import Bezel.BezelMod;
    import Bezel.Logger;
    import Bezel.GCFW.Events.EventTypes;
    import com.giab.games.gcfw.GV;
    import com.giab.games.gcfw.constants.DropType;
    import com.giab.games.gcfw.constants.BattleMode;
    import com.giab.games.gcfw.constants.IngameStatus;
    import com.giab.games.gcfw.constants.ScreenId;
    import com.giab.games.gcfw.entity.TalismanFragment;
    import com.giab.games.gcfw.mcDyn.McDropIconOutcome;

    import data.AV;
    import goals.GoalManager;

    import ui.ModButtons;
    import ui.TalismanShop;
    import ui.IconTooltipPreview;
    import ui.MouseTargetTracker;
    import ui.ScrSlotSettings;
    import ui.SystemToast;
    import ui.ReceivedToast;
    import ui.MessageLog;
    import ui.ItemColors;
    import ui.MessageLogPanel;
    import ui.ScrDebugOptions;
    import ui.ScrGameElements;
    import ui.ConnectionPanel;
    import ui.DisconnectPanel;
    import ui.OfflineItemsPanel;
    import ui.OfflineItemsCollector;

    import ui.MainMenuUI;

    import deathlink.DeathLinkHandler;

    import patch.ModeSelectorInterceptor;
    import patch.ProgressionBlocker;
    import patch.TalismanFragmentTooltipOverlay;
    import unlockers.SkillUnlocker;
    import unlockers.TraitUnlocker;
    import unlockers.LevelUnlocker;
    import unlockers.StageUnlocker;
    import unlockers.TalismanUnlocker;
    import unlockers.ShadowCoreUnlocker;
    import unlockers.AchievementUnlocker;

    import net.ApStateSync;
    import net.ConnectionManager;

    import tracker.FieldLogicEvaluator;
    import tracker.LogicEvaluator;
    import tracker.AchievementLogicEvaluator;
    import tracker.StageTinter;
    import tracker.LogicHelper;

    import patch.WizStashes;
    import patch.FirstPlayBypass;
    import patch.EarlyExitOutcome;
    import patch.VictoryRestartButton;
    import patch.RetryButtonSkillPointsRefresh;
    import patch.FrostbornFreeBuildings;
    import patch.GemPouchSuppressor;
    import patch.SteamAchievementSuppressor;
    import patch.DifficultyXpScaler;
    import patch.HollowGemInjector;
    import patch.StartingGemSuppressor;
    import patch.WavePrePatcher;
    import patch.LinkedWaveEarlyCredit;
    import patch.ExtraShadowCorePerWave;
    import patch.OrbIntactWaveFix;
    import patch.RitualSpawnPatcher;
    import patch.AchievementPanelPatcher;
    import patch.ApStatsTab;
    import patch.SaveSlotDeleteFix;
    import patch.LoadSlotBadgePatch;
    import patch.SkillsTooltipOverlay;
    import patch.SkillTypeTooltipOverlay;

    import save.FileHandler;
    import save.SaveManager;

    
    

    /**
     * Main mod class — orchestrates all subsystems.
     *
     * Subsystems:
     *   ConnectionManager        — AP protocol, WebSocket lifecycle, toasts
     *   ConnectionPanel          — Connection UI overlay (self-managing)
     *   ModeSelectorInterceptor  — Mode button / delete button hooks
     *   ProgressionBlocker       — Reverts auto-unlocks after battles
     *   SkillUnlocker            — Skill unlock logic
     *   TraitUnlocker            — Battle trait unlock logic
     *   StageUnlocker            — Stage / tile unlock logic
     *   LevelUnlocker            — Wizard level / XP bonus logic
     *   DeathLinkHandler         — DeathLink send/receive and punishment application
     *   GoalManager              — Detects goal completion, fires onGoalReached once
     *   SaveManager              — Slot JSON persistence (coordinates FileHandler/ConnectionManager/LevelUnlocker)
     *   FileHandler              — Raw slot file I/O
     *   SystemToast              — On-screen system/sent-item notifications
     *   ReceivedToast            — On-screen received-item notifications
     *   ScrDebugOptions          — Debug panel
     */
    public class ArchipelagoMod extends MovieClip implements BezelMod {

        // VERSION is the authoritative mod version: shown on the main menu and
        // handed to UpdateChecker.fetchReleases() to compare against the latest
        // GitHub release tag (and to decide whether any newer release is flagged
        // BREAKING). Keep in step with APWORLD_VERSION and with world_version in
        // apworld/gcfw/archipelago.json.
        public function get VERSION():String           { return "0.0.6.4"; }
        public function get MOD_NAME():String          { return "ArchipelagoMod"; }
        public function get BEZEL_VERSION():String     { return "2.1.1"; }
        public function get APWORLD_VERSION():String   { return "0.6.2"; }
        public function get RELEASE_CHANNEL():String   { return ""; }

        private static const TOAST_OFFSET_X:Number      = 52;
        private static const TOAST_OFFSET_Y:Number      = 10;
        private static const ITEM_TOAST_OFFSET_Y:Number = 18; // game pixels from top edge

        // L5 entry requires Bolt (715), Beam (716), Barrage (717), Freeze (712).
        // When the L5 field token arrives we send a free LocationScouts(hint)
        // for whichever of these the player doesn't yet own, so the publicly-
        // visible hint shows where each missing skill is.
        private static const L5_SKILL_AP_IDS:Array = [712, 715, 716, 717];

        private var _logger:Logger;
        private var _bezel:Bezel;
        private var _modButtons:ModButtons;
        private var _talismanShop:TalismanShop;
        private var _talismanFragmentTooltip:TalismanFragmentTooltipOverlay;
        private var _slotSettings:ScrSlotSettings;

        private var _systemToast:SystemToast;
        private var _systemToastOnStage:Boolean = false;

        private var _receivedToast:ReceivedToast;
        private var _receivedToastOnStage:Boolean = false;

        private var _messageLog:MessageLog;
        private var _messageLogPanel:MessageLogPanel;
        private var _messageLogOnStage:Boolean = false;

        private var _debugOptions:ScrDebugOptions;
        private var _gameElements:ScrGameElements;
        private var _progressionBlocker:ProgressionBlocker;
        private var _connectionManager:ConnectionManager;
        private var _apStateSync:ApStateSync;
        private var _connectionPanel:ConnectionPanel;
        private var _disconnectPanel:DisconnectPanel;
        private var _disconnectPanelOnStage:Boolean = false;
        private var _offlineItemsPanel:OfflineItemsPanel;
        private var _offlineItemsCollector:OfflineItemsCollector;
        private var _modeInterceptor:ModeSelectorInterceptor;
        private var _deathLinkHandler:DeathLinkHandler;
        private var _goalManager:GoalManager;
        private var _fileHandler:FileHandler;
        private var _saveManager:SaveManager;
        private var _skillUnlocker:SkillUnlocker;
        private var _traitUnlocker:TraitUnlocker;
        private var _stageUnlocker:StageUnlocker;
        private var _levelUnlocker:LevelUnlocker;
        private var _talismanUnlocker:TalismanUnlocker;
        private var _shadowCoreUnlocker:ShadowCoreUnlocker;
        private var _achievementUnlocker:AchievementUnlocker;
        private var _firstPlayBypass:FirstPlayBypass;
        private var _earlyExitOutcome:EarlyExitOutcome;
        private var _victoryRestartButton:VictoryRestartButton;
        private var _retryButtonSkillPointsRefresh:RetryButtonSkillPointsRefresh;
        private var _frostbornFreeBuildings:FrostbornFreeBuildings;
        private var _gemPouchSuppressor:GemPouchSuppressor;
        private var _steamAchSuppressor:SteamAchievementSuppressor;
        private var _hollowGemInjector:HollowGemInjector;
        private var _startingGemSuppressor:StartingGemSuppressor;
        private var _wavePrePatcher:WavePrePatcher;
        private var _linkedWaveEarlyCredit:LinkedWaveEarlyCredit;
        private var _extraShadowCorePerWave:ExtraShadowCorePerWave;
        private var _orbIntactWaveFix:OrbIntactWaveFix;
        private var _ritualSpawnPatcher:RitualSpawnPatcher;
        private var _fieldLogicEvaluator:FieldLogicEvaluator;
        private var _logicEvaluator:LogicEvaluator;
        private var _achievementLogicEvaluator:AchievementLogicEvaluator;
        private var _logicHelper:LogicHelper;
        private var _stageTinter:StageTinter;
        private var _achPanelPatcher:AchievementPanelPatcher;
        private var _apStatsTab:ApStatsTab;
        // Master switch for the injected "Archipelago" Stats tab. Off for now —
        // the tab is incomplete, so it's hidden in-game while the tracking code
        // (SaveManager stats, attempt/outcome recording) keeps running underneath.
        // Flip to true to re-enable the UI once it's finished.
        private static const SHOW_AP_STATS_TAB:Boolean = false;
        private var _iconTooltipPreview:IconTooltipPreview;
        private var _skillsTooltipOverlay:SkillsTooltipOverlay;
        private var _skillTypeTooltipOverlay:SkillTypeTooltipOverlay;
        private var _saveSlotDeleteFix:SaveSlotDeleteFix;
        private var _loadSlotBadgePatch:LoadSlotBadgePatch;

        private var _keyListenerAdded:Boolean  = false;
        private var _needsConnection:Boolean   = false;
        private var _lastScreen:int            = -1;
        // Tracks the prior frame's GV.ingameCore.ingameStatus so we can detect
        // an in-place level restart (outcome panel's Retry button calls
        // initializer.setScene1 without changing currentScreen, so the
        // screen-transition cleanup never fires). -1 = not initialized / not in INGAME.
        private var _lastIngameStatus:int      = -1;
        // Per-level AP stats tracking (Journey battles only). _attemptCounted
        // latches one attempt per battle instance; _currentBattleStrId is the
        // stage of the in-progress Journey battle (set once waves start), used to
        // attribute the win/loss and any achievements earned. Both reset on every
        // stage init (fresh entry or in-place retry) and on leaving INGAME.
        private var _attemptCounted:Boolean    = false;
        private var _currentBattleStrId:String = null;
        private var _mapTilesUnlocked:Boolean  = false;
        // Standalone gate — true once the player has confirmed (or implicitly chosen)
        // standalone play for the current slot. Standalone slots leave _active=false
        // so the mod is fully inert: no SAVE_SAVE listener, no EXIT_FRAME loop, no
        // ProgressionBlocker, no UI on stage, no per-frame patcher work.
        private var _standalone:Boolean        = false;
        // AP-mode activation flag. False until the player commits to Archipelago
        // for the current slot (auto-reconnect from saved creds, or Connect on the
        // ConnectionPanel). All game-modifying hooks are gated by this.
        private var _active:Boolean            = false;
        private var _pendingSyncItems:Array    = null; // deferred full-sync when GV.ppd was null
        private var _lastPpd:Object            = null; // tracks ppd identity to detect slot changes
        private var _stagesPopulated:Boolean   = false; // tracks if stage data has been loaded into AV

        private var _mainMenuUI:MainMenuUI;
        private var _dbgFrameCounter:int = 0; // for throttled screen logging

        // Items sent to AP during the current level session (via PrintJSON onItemSent).
        // Each entry is { name:String, apId:int }. Logged, used to inject AP-relevant
        // drop icons (e.g. shadow cores) onto the ending screen after a short post-level
        // countdown so late-arriving async packets are included, then cleared.
        private var _sessionDrops:Array = [];
        // TalismanFragment objects granted by AP during the current level session.
        // Captured from grantFragment(apId) return values so we can show one drop icon
        // per AP-granted fragment without duplicating monster-drop fragments (which
        // are tracked separately via GV.ingameCore.ocLootTalFrags).
        private var _sessionGrantedFragments:Array = [];
        // Stage strIds unlocked this session by per-stage progressive items —
        // _injectApDropIcons reads these to emit a stage-specific FieldTokenDropIcon
        // (1616) or WizStashKeyDropIcon (1619) for each copy received. Populated
        // in the corresponding _grant…ProgressivePerStage functions.
        private var _sessionFieldStageProgressiveUnlocks:Array = [];
        private var _sessionStashStageProgressiveUnlocks:Array = [];
        // Internal achievement gameIds earned this level whose AP location was
        // excluded at gen time (effort threshold, untrackable, Trial-only,
        // Endurance disabled). _injectApDropIcons emits a vanilla achievement
        // drop icon for each so the player still sees the unlock at level end;
        // vanilla skill points already flow because we don't suppress SP for
        // excluded achievements.
        private var _sessionExcludedAchievementGameIds:Array = [];
        private var _levelEndCountdown:int = -1; // frames remaining; -1 = inactive

        public function ArchipelagoMod() {
            super();
            _logger = Logger.getLogger(MOD_NAME);
        }

        // -----------------------------------------------------------------------
        // Lifecycle

        public function bind(bezel:Bezel, gameObjects:Object):void
        {
            try
            {
                _bezel = bezel;

                // Initialize AV (Archipelago Variables) early so all subsystems have access
                AV.setLogger(_logger);
                AV.initialize();

                // Create subsystems
                _messageLog    = new MessageLog();
                _systemToast   = new SystemToast();
                _receivedToast = new ReceivedToast();
                _systemToast.messageLog = _messageLog;
                _messageLogPanel = new MessageLogPanel(_messageLog);
                _messageLogPanel.onSubmit = onChatSubmit;
                _fileHandler   = new FileHandler(_logger, MOD_NAME);
                _skillUnlocker      = new SkillUnlocker(_logger, MOD_NAME, _receivedToast);
                _traitUnlocker      = new TraitUnlocker(_logger, MOD_NAME, _receivedToast);
                _stageUnlocker      = new StageUnlocker(_logger, MOD_NAME);
                _levelUnlocker      = new LevelUnlocker(_logger, MOD_NAME, _receivedToast);
                _talismanUnlocker   = new TalismanUnlocker(_logger, MOD_NAME, _receivedToast);
                _shadowCoreUnlocker = new ShadowCoreUnlocker(_logger, MOD_NAME, _receivedToast);
                // Note: _achievementUnlocker will be initialized after _connectionManager is created
                _wavePrePatcher     = new WavePrePatcher(_logger, MOD_NAME);
                _linkedWaveEarlyCredit = new LinkedWaveEarlyCredit(_logger, MOD_NAME);
                _extraShadowCorePerWave = new ExtraShadowCorePerWave(_logger, MOD_NAME);
                _orbIntactWaveFix = new OrbIntactWaveFix(_logger, MOD_NAME);
                _ritualSpawnPatcher = new RitualSpawnPatcher(_logger, MOD_NAME);
                _firstPlayBypass    = new FirstPlayBypass(_logger, MOD_NAME);
                _earlyExitOutcome = new EarlyExitOutcome(_logger, MOD_NAME);
                _victoryRestartButton = new VictoryRestartButton(_logger, MOD_NAME);
                _retryButtonSkillPointsRefresh = new RetryButtonSkillPointsRefresh(_logger, MOD_NAME);
                _frostbornFreeBuildings = new FrostbornFreeBuildings(_logger, MOD_NAME);
                _gemPouchSuppressor = new GemPouchSuppressor(_logger, MOD_NAME);
                _steamAchSuppressor = new SteamAchievementSuppressor(_logger, MOD_NAME);
                _hollowGemInjector = new HollowGemInjector(_logger, MOD_NAME);
                _startingGemSuppressor = new StartingGemSuppressor(_logger, MOD_NAME);
                _saveSlotDeleteFix     = new SaveSlotDeleteFix(_logger, MOD_NAME);
                _loadSlotBadgePatch    = new LoadSlotBadgePatch(_logger, MOD_NAME, _fileHandler);

                // In-game tracker (stage light tinting + logic evaluation)
                _fieldLogicEvaluator        = new FieldLogicEvaluator(_logger, MOD_NAME);
                _logicEvaluator             = new LogicEvaluator(_logger, MOD_NAME);
                _achievementLogicEvaluator  = new AchievementLogicEvaluator(_logger, MOD_NAME);
                _fieldLogicEvaluator.setLogicEvaluator(_logicEvaluator);

                // WizStashes uses the field evaluator to decide whether to
                // keep the stash locked / show the hover tooltip.
                WizStashes.setEvaluator(_fieldLogicEvaluator);

                _debugOptions  = new ScrDebugOptions(this);
                _gameElements  = new ScrGameElements(_fieldLogicEvaluator);
                _slotSettings  = new ScrSlotSettings();

                // Connection manager — AP protocol + WebSocket
                _connectionManager = new ConnectionManager(_logger, MOD_NAME, _systemToast);
                _connectionManager.setReceivedToast(_receivedToast);
                _connectionManager.setMessageLog(_messageLog);
                _connectionManager.onConnected             = onApConnected;
                _connectionManager.onFullSync              = syncWithAP;
                // Wrap grantItem so every live receipt persists the updated
                // AV.sessionData snapshot to the slot file. Field tokens and
                // stash unlocks live only in AV.sessionData, so without this
                // a token received between full-syncs would be lost on relaunch.
                _connectionManager.onItemReceived          = function(apId:int):void {
                    grantItem(apId);
                    if (_saveManager != null) _saveManager.saveSlotData();
                };
                _connectionManager.onItemSent              = function(itemName:String, apId:int, recipientName:String, isForMe:Boolean, flags:int):void {
                    _sessionDrops.push({ name: itemName, apId: apId, recipient: recipientName, isForMe: isForMe, flags: flags });
                    _logger.log(MOD_NAME, "sessionDrop+ [" + (_sessionDrops.length - 1) + "] "
                        + itemName + " (apId=" + apId + ") → " + recipientName + (isForMe ? " (self)" : ""));
                };
                _connectionManager.onError                 = onConnectionError;
                _connectionManager.onPanelReset            = onConnectionPanelReset;
                _connectionManager.onUnexpectedDisconnect  = onApUnexpectedlyDisconnected;
                // Scout cache may land after L5 was already unlocked (full-sync
                // path). Re-check the trigger once names/locations are resolved.
                _connectionManager.onScoutsUpdated         = _maybeSendL5SkillHints;
                _connectionManager.onDataStorageRetrieved  = function(keys:Object):void {
                    // L5 hint state — keyed off _read_hints_T_S; populated
                    // server-side whenever any LocationScouts(hint) is issued
                    // for this slot. Set the in-memory flag if our 4 skill
                    // items are already publicly hinted so we don't re-issue.
                    _applyL5HintStateFromKeys(keys);

                    if (_apStateSync == null) return;
                    _apStateSync.onRetrieved(keys);
                    // If syncWithAP already finished (Retrieved arrived late),
                    // apply restored XP straight into GV.ppd and persist. The
                    // syncWithAP path also drains pendingState — whichever
                    // runs second is a no-op because pendingState is cleared.
                    if (_apStateSync.pendingState != null) {
                        var changes:int = _apStateSync.applyPendingState();
                        if (changes > 0) {
                            // Restored XP changes natural wizard level, so
                            // applyBonusLevels has to recompute the A4-trial
                            // bonus offset to keep the displayed level consistent.
                            if (_levelUnlocker != null) _levelUnlocker.applyBonusLevels();
                            if (_saveManager != null) _saveManager.saveSlotData();
                        }
                    }
                };
                _connectionManager.load();

                // AP DataStorage sync — persists stage XP server-side so
                // a fresh local slot can re-hydrate the game state.
                _apStateSync = new ApStateSync(_logger, MOD_NAME, _connectionManager);

                // Initialize achievement unlocker
                _achievementUnlocker = new AchievementUnlocker(_logger, MOD_NAME, _connectionManager, _receivedToast);
                _achievementUnlocker.loadData();
                _achievementLogicEvaluator.loadData();

                // ProgressionBlocker: intercepts SAVE_SAVE and reverts game auto-unlocks.
                _progressionBlocker = new ProgressionBlocker(_logger, MOD_NAME);

                // Logic helper (thin wrapper for external callers e.g. debug UI)
                _logicHelper = new LogicHelper(_logger, MOD_NAME, _fieldLogicEvaluator);

                _achPanelPatcher = new AchievementPanelPatcher(_logger, MOD_NAME);
                _achPanelPatcher.setAchievementLogicEvaluator(_achievementLogicEvaluator);

                // "Archipelago" tab on the vanilla Stats panel. Content comes from
                // _buildApStatsData so the tab is a generic AP-stats surface.
                _apStatsTab = new ApStatsTab(_logger, MOD_NAME);
                _apStatsTab.dataProvider = _buildApStatsData;

                // When an achievement check is sent, credit it to the current
                // battle's stage (Stats tab) and refresh the panel so the
                // achievement leaves "In Logic" without waiting for the next item grant.
                _achievementUnlocker.onChecked = _onAchievementChecked;
                // Excluded-from-AP achievements still earn vanilla SP — record
                // their gameIds so the level-end drop screen renders an icon.
                _achievementUnlocker.onAchievementSkipped = _onExcludedAchievementUnlocked;

                _stageTinter = new StageTinter(_logger, MOD_NAME, _connectionManager, _fieldLogicEvaluator);
                _iconTooltipPreview = new IconTooltipPreview(_fieldLogicEvaluator, _achievementLogicEvaluator);
                _skillsTooltipOverlay = new SkillsTooltipOverlay(_logger, MOD_NAME, _achievementUnlocker);
                _skillTypeTooltipOverlay = new SkillTypeTooltipOverlay(_logger, MOD_NAME);

                // Button factory — owns all mod buttons on selector + main menu
                _modButtons = new ModButtons(_logger, MOD_NAME, _connectionManager, _fieldLogicEvaluator);
                _modButtons.onSettingsClick  = onSettingsClicked;
                _modButtons.onApDebugClick   = _toggleDebugOptions;
                _modButtons.onGameElementClick = _toggleGameElements;
                _modButtons.onChangelogClick = openChangelog;
                _modButtons.onCreditsClick   = openCredits;

                // AP Shop — hover popup on the talisman screen for buying the
                // perfect-placement talisman fragments with shadow cores.
                _talismanShop = new TalismanShop(_logger, MOD_NAME, _talismanUnlocker);

                // Marks AP-sourced fragments with an "Archipelago item" line in
                // their vanilla hover tooltip (inventory / active slots).
                _talismanFragmentTooltip = new TalismanFragmentTooltipOverlay(
                    _logger, MOD_NAME, _talismanUnlocker);

                // Disconnect banner (shown when AP drops unexpectedly)
                _disconnectPanel = new DisconnectPanel();
                _disconnectPanel.onReconnect = onDisconnectPanelReconnect;

                // Offline items grid — popup window of items received while offline.
                _offlineItemsPanel     = new OfflineItemsPanel();
                _offlineItemsPanel.tooltipRenderer = _renderOfflineTooltip;
                _offlineItemsCollector = new OfflineItemsCollector(_logger, MOD_NAME, _offlineItemsPanel);
                _offlineItemsCollector.onSeenApIdsChanged = _persistSeenOfflineApIds;

                _saveManager = new SaveManager(_logger, MOD_NAME,
                _fileHandler, _connectionManager, _levelUnlocker);
                _saveManager.shadowCoreUnlocker = _shadowCoreUnlocker;
                _saveManager.talismanUnlocker   = _talismanUnlocker;
                _levelUnlocker.onDataChanged = _saveManager.saveSlotData;

                _deathLinkHandler = new DeathLinkHandler(_logger, MOD_NAME, _systemToast);
                _deathLinkHandler.onPlayerDied         = onPlayerDied;
                _deathLinkHandler.onPunishmentReceived = onPunishmentReceived;
                _connectionManager.onDeathLinkReceived = onDeathLinkReceived;

                _goalManager = new GoalManager(_logger, MOD_NAME, _systemToast);
                _goalManager.onGoalReached = onGoalReached;

                // Main menu UI — version label, update badge, changelog
                _mainMenuUI = new MainMenuUI(_logger, MOD_NAME, _fileHandler, _modButtons);

                // Connection panel (lazy — created on first use)
                _connectionPanel = null;

                // Mode-selector interceptor
                _modeInterceptor = new ModeSelectorInterceptor(_logger, MOD_NAME, _systemToast);
                _modeInterceptor.onModeIntercepted    = onModeIntercepted;
                _modeInterceptor.onSlotDeleteWarning   = onSlotDeleteWarning;
                _modeInterceptor.onSlotDeleteConfirmed = onSlotDeleteConfirmed;

                // ENTER_FRAME runs unconditionally — it owns the screen-transition
                // router that decides whether to activate AP mode for the current slot.
                // All game-modifying hooks (SAVE_SAVE listener, EXIT_FRAME loop,
                // ProgressionBlocker, WizStashes.apply, per-frame patcher work) are
                // deferred to _activateApMode() and only run when the player has
                // confirmed Archipelago play for the current slot.
                addEventListener(Event.ENTER_FRAME, onEnterFrame, false, 0, true);
                _logger.log(MOD_NAME, "ArchipelagoMod loaded — router idle, AP inactive");
            } catch (err:Error) {
                _logger.log(MOD_NAME, "BIND ERROR: " + err.message + "\n" + err.getStackTrace());
            }
        }

        public function unload():void {
            removeEventListener(Event.ENTER_FRAME, onEnterFrame);
            removeEventListener(Event.EXIT_FRAME, onExitFrame);
            if (_talismanShop != null) {
                _talismanShop.dispose();
                _talismanShop = null;
            }
            if (_iconTooltipPreview != null) {
                _iconTooltipPreview.dispose();
                _iconTooltipPreview = null;
            }
            MouseTargetTracker.disable();
            _talismanFragmentTooltip = null;
            if (_bezel != null) _bezel.removeEventListener(EventTypes.SAVE_SAVE, onSaveSave);
            if (_connectionManager != null) {
                _connectionManager.unload();
                _connectionManager = null;
            }
            if (_progressionBlocker != null) {
                _progressionBlocker.disable();
                _progressionBlocker = null;
            }
            if (_modeInterceptor != null) {
                _modeInterceptor.unhook();
                _modeInterceptor = null;
            }
            if (this.stage != null) {
                this.stage.removeEventListener(Event.RESIZE, onStageResize);
            }
            if (_systemToast != null && _systemToast.parent != null) {
                _systemToast.parent.removeChild(_systemToast);
            }
            _systemToast = null;
            _systemToastOnStage = false;
            if (_receivedToast != null && _receivedToast.parent != null) {
                _receivedToast.parent.removeChild(_receivedToast);
            }
            _receivedToast = null;
            _receivedToastOnStage = false;
            if (_messageLogPanel != null) {
                if (_messageLogPanel.isOpen) _messageLogPanel.close();
                if (_messageLogPanel.parent != null) _messageLogPanel.parent.removeChild(_messageLogPanel);
            }
            _messageLogPanel = null;
            if (_messageLog != null) _messageLog.flushPending();
            _messageLog = null;
            _messageLogOnStage = false;
            if (_keyListenerAdded && this.stage != null) {
                this.stage.removeEventListener(KeyboardEvent.KEY_DOWN, onKeyDown);
                _keyListenerAdded = false;
            }
            if (_debugOptions != null && _debugOptions.isOpen) {
                _debugOptions.close();
            }
            _debugOptions = null;
            if (_gameElements != null && _gameElements.isOpen) {
                _gameElements.close();
            }
            _gameElements = null;
            if (_connectionPanel != null) {
                _connectionPanel.dismiss();
            }
            _connectionPanel = null;
            if (_disconnectPanel != null && _disconnectPanel.parent != null) {
                _disconnectPanel.parent.removeChild(_disconnectPanel);
            }
            _disconnectPanel = null;
            _disconnectPanelOnStage = false;
            if (_modButtons != null) _modButtons.removeFromSelector();
            if (_slotSettings != null) _slotSettings.close();
            if (_mainMenuUI != null) { _mainMenuUI.dispose(); _mainMenuUI = null; }
            _logger.log(MOD_NAME, "ArchipelagoMod unloaded");
        }

        // -----------------------------------------------------------------------
        // Standalone gate — Archipelago activation lifecycle
        //
        // The mod stays inert until the player commits to AP mode for the
        // current save slot (auto-reconnect from saved creds, or Connect on
        // the ConnectionPanel). Standalone slots never call _activateApMode,
        // so all of these hooks remain unattached and the game runs vanilla:
        //   - SAVE_SAVE listener  (would revert game auto-unlocks)
        //   - EXIT_FRAME listener (would re-apply locked-stash overdraw)
        //   - ProgressionBlocker  (would intercept post-battle saves)
        //   - WizStashes.apply    (would relocate stash data globally)
        //   - All UI panels       (toasts, log, disconnect, offline items)
        //   - All per-frame patcher work (gated in onEnterFrame)
        //
        // _deactivateApMode reverses everything, including the global
        // GV.stageCollection stash relocation (WizStashes.apply/revert), so a
        // standalone slot loaded next runs fully vanilla — no AP state leftover.

        /**
         * Activate Archipelago mode for the current slot. Idempotent.
         * Attaches all game-modifying hooks and primes the connection layer.
         * Called from startConnectionForSlot after the routing decision.
         */
        private function _activateApMode():void {
            if (_active) return;
            _active     = true;
            _standalone = false;

            // Z-order truth for the mod's coordinate-driven hovers (field
            // tooltip, AP Shop, locked-mode tooltips, Hollow Gem button,
            // In-Logic button). Installs its stage listener lazily on first use.
            MouseTargetTracker.enable();

            // Game hooks
            _bezel.addEventListener(EventTypes.SAVE_SAVE, onSaveSave);
            _progressionBlocker.enable(_bezel);
            // Block Steam achievement unlocks for the AP session. Runs here
            // (before the interceptor re-dispatches the slot click and the
            // vanilla save-load fires) so the on-load Steam sync is suppressed
            // too — not just the battle-end path.
            if (_steamAchSuppressor != null) _steamAchSuppressor.suppress();
            // EXIT_FRAME fires after every ENTER_FRAME handler on the
            // stage has completed, so vanilla's redrawHighBuildings (which
            // can run inside Main.doEnterFrame on level-load frames) is
            // guaranteed to be done before our handler. Used to re-apply
            // the locked-stash overdraw without a single-frame flash of
            // the unmodified stash sprite.
            addEventListener(Event.EXIT_FRAME, onExitFrame, false, 0, true);

            // WizStashes.apply mutates GV.stageCollection (moves stashes from
            // Endurance to Journey mode). The mutation is global (per-process,
            // not per-save), so _deactivateApMode calls WizStashes.revert to
            // put it back — otherwise a standalone slot loaded next keeps the
            // relocated stashes. apply() is idempotent (self-guarded).
            patchWizStashModes();

            // Normalize every achievement to a flat 1 SP for the AP session
            // (vanilla awards 1/2/3). GV.achiCollection is a per-process
            // singleton, so _deactivateApMode calls restoreSkillPointValues to
            // put the vanilla values back — otherwise a standalone slot loaded
            // next keeps the nerfed values.
            if (_achievementUnlocker != null) _achievementUnlocker.normalizeSkillPointValues();

            // Correct the in-game achievement descriptions whose vanilla text
            // misstates the real unlock condition (flagged vanilla_correction in
            // achievement_logic.json). Snapshots originals; _deactivateApMode
            // calls restoreDescriptionCorrections so a standalone slot loaded
            // next shows vanilla text.
            if (_achievementUnlocker != null) _achievementUnlocker.applyDescriptionCorrections();

            _logger.log(MOD_NAME, "AP MODE ACTIVATED — slot=" + (_saveManager != null ? _saveManager.currentSlot : -1));
        }

        /**
         * Deactivate Archipelago mode and tear down everything reversible.
         * Called when the player returns to MAINMENU so the next slot's
         * routing decision starts from a clean slate.
         */
        private function _deactivateApMode():void {
            if (!_active) {
                // Even if AP was never activated this session, clear the
                // standalone flag so a subsequent slot pick re-routes fresh.
                _standalone = false;
                return;
            }
            _active     = false;
            _standalone = false;

            // Game hooks
            if (_bezel != null) _bezel.removeEventListener(EventTypes.SAVE_SAVE, onSaveSave);
            if (_progressionBlocker != null) _progressionBlocker.disable();
            removeEventListener(Event.EXIT_FRAME, onExitFrame);
            // Re-enable Steam achievements so a standalone/vanilla slot loaded
            // next earns them normally.
            if (_steamAchSuppressor != null) _steamAchSuppressor.restore();
            // Detach the Endurance/Trial button block listeners + stage-token
            // interceptor. Otherwise they survive into a standalone save and
            // keep Trial unclickable via stale _disableTrial.
            if (_firstPlayBypass != null) _firstPlayBypass.deactivate();
            // Put the wizard stashes back into Endurance mode. GV.stageCollection
            // is global (per-process), so without this a standalone slot loaded
            // next would keep the AP-run stash relocation.
            WizStashes.revert(_logger, MOD_NAME);
            // Remove the injected achievements-panel UI (group filter, search
            // field, hidden filter slot) and un-hide the vanilla Reset button.
            // pnlAchievements is persistent, so it would otherwise leak into a
            // standalone save's achievements screen.
            if (_achPanelPatcher != null) _achPanelPatcher.unpatch();
            // Remove the injected "Archipelago" Stats tab. pnlStats is persistent,
            // so it would otherwise leak into a standalone save's stats screen.
            if (_apStatsTab != null) _apStatsTab.unpatch();
            // Put vanilla per-achievement skill-point values back (AP mode
            // normalized every achievement to 1 SP). GV.achiCollection is
            // global/per-process, so a standalone slot loaded next would keep
            // the nerfed values without this.
            if (_achievementUnlocker != null) _achievementUnlocker.restoreSkillPointValues();
            // Put vanilla achievement descriptions back (AP mode overwrote the
            // mislabeled ones with corrected text). GV.achiCollection is
            // global/per-process, so a standalone slot loaded next would keep
            // the patched descriptions without this.
            if (_achievementUnlocker != null) _achievementUnlocker.restoreDescriptionCorrections();
            // Detach the outcome / pause-menu button listeners. EarlyExitOutcome
            // sits on the persistent scrOptions singleton and would otherwise
            // hijack the vanilla pause-menu Return/Restart buttons in a
            // standalone battle; the other two ride the outcome panel.
            if (_earlyExitOutcome != null) _earlyExitOutcome.detach();
            if (_victoryRestartButton != null) _victoryRestartButton.detach();
            if (_retryButtonSkillPointsRefresh != null) _retryButtonSkillPointsRefresh.detach();
            // Remove the AP Shop button + popup from the (persistent) talisman
            // panel so it doesn't linger into a standalone save.
            if (_talismanShop != null) _talismanShop.dispose();
            // Detach the custom field tooltip panel so a standalone save gets
            // the vanilla tooltip with zero AP leftovers.
            if (_iconTooltipPreview != null)
                _iconTooltipPreview.dispose();
            // Drop the shared stage MOUSE_MOVE listener behind the hover gates.
            MouseTargetTracker.disable();

            // Reset the per-battle AP patchers. Their per-stage decision locks
            // (GemPouchSuppressor._lockedSuppress, HollowGemInjector._lockedActive
            // / _leechStatBaseline) and injected Hollow-Gem button would otherwise
            // carry stale into the next AP battle (AP → standalone → AP) or linger
            // when AP is torn down mid-battle by an exit straight to the main menu
            // (that path skips _resetPerLevelState because _active is already
            // cleared by the time the INGAME→MAINMENU reset block runs).
            if (_gemPouchSuppressor != null)
                _gemPouchSuppressor.resetIngame();
            if (_hollowGemInjector != null)
                _hollowGemInjector.resetIngame();
            // Drop the AP difficulty XP scaling so a standalone/vanilla save
            // loaded next earns vanilla battle XP. DifficultyXpScaler.apply only
            // runs while AP is active, but the last value it wrote to
            // GV.selectorCore.traitsXpMult persists until vanilla recomputes it —
            // restore the vanilla base now so standalone never sees AP scaling.
            DifficultyXpScaler.restoreVanilla();

            // Connection
            if (_connectionManager != null) _connectionManager.disconnectAndReset();

            // Detach UI from stage so a standalone slot loaded next gets
            // a fully clean stage.
            if (_systemToast != null && _systemToast.parent != null) {
                _systemToast.parent.removeChild(_systemToast);
            }
            _systemToastOnStage = false;
            if (_receivedToast != null && _receivedToast.parent != null) {
                _receivedToast.parent.removeChild(_receivedToast);
            }
            _receivedToastOnStage = false;
            if (_messageLogPanel != null) {
                if (_messageLogPanel.isOpen) _messageLogPanel.close();
                if (_messageLogPanel.parent != null) _messageLogPanel.parent.removeChild(_messageLogPanel);
            }
            if (_messageLog != null) _messageLog.flushPending();
            _messageLogOnStage = false;
            if (_disconnectPanel != null && _disconnectPanel.parent != null) {
                _disconnectPanel.parent.removeChild(_disconnectPanel);
            }
            _disconnectPanelOnStage = false;
            if (_connectionPanel != null) _connectionPanel.dismiss();

            // Remove the AP-mode stage listeners. Both are added lazily inside the
            // AP-gated section of onEnterFrame (KEY_DOWN debug hotkey / message-log
            // toggle, and RESIZE toast repositioning). They previously came off
            // only in unload(), so after AP → standalone they survived on the
            // persistent stage and the backtick key kept feeding AP's onKeyDown.
            if (this.stage != null) {
                if (_keyListenerAdded) {
                    this.stage.removeEventListener(KeyboardEvent.KEY_DOWN, onKeyDown);
                    _keyListenerAdded = false;
                }
                this.stage.removeEventListener(Event.RESIZE, onStageResize);
            }

            // Reset transient session state
            if (_systemToast != null) _systemToast.clear();
            if (_receivedToast != null) {
                _receivedToast.clear();
                _receivedToast.setSuppressed(false);
            }
            if (_offlineItemsCollector != null) _offlineItemsCollector.reset();
            // Disable DeathLink and drop any queued-but-unapplied punishments so
            // they can't fire in a standalone save or bleed into a later AP run.
            if (_deathLinkHandler != null) _deathLinkHandler.deactivate();
            if (_goalManager != null) _goalManager.reset();
            if (_achievementUnlocker != null) _achievementUnlocker.resetReportedAchievements();
            if (_apStateSync != null) _apStateSync.reset();
            if (_stageTinter != null) _stageTinter.reset();
            if (_modButtons != null) {
                _modButtons.settingsVisible = false;
                _modButtons.removeFromSelector();
            }
            if (_slotSettings != null && _slotSettings.isOpen) _slotSettings.close();
            // Drop the debug menu so the next AP activation rebuilds it fresh.
            // Without this it survives AP → standalone → AP and its stale display
            // list / listeners leave the reopened menu unclickable.
            if (_debugOptions != null) _debugOptions.dispose();
            if (_gameElements != null) _gameElements.dispose();
            if (_mainMenuUI != null) _mainMenuUI.hide();

            _sessionDrops = [];
            _sessionGrantedFragments = [];
            _sessionFieldStageProgressiveUnlocks = [];
            _sessionStashStageProgressiveUnlocks = [];
            _sessionExcludedAchievementGameIds = [];
            _levelEndCountdown = -1;
            _needsConnection = false;

            _logger.log(MOD_NAME, "AP MODE DEACTIVATED — mod is now inert");
        }

        /** Mark the current slot as standalone (no AP). Mod stays inert. */
        private function _enterStandaloneMode():void {
            // If AP was previously active for some reason, tear it down first.
            if (_active) _deactivateApMode();
            _standalone = true;
            _logger.log(MOD_NAME, "STANDALONE MODE — slot=" + (_saveManager != null ? _saveManager.currentSlot : -1) + " — mod inert");
        }

        // -----------------------------------------------------------------------
        // Delegating wrappers — used by ScrDebugOptions and external callers.
        //
        // Deliberately NO unlockSkill / unlockBattleTrait passthroughs. They
        // existed, and the debug menu used them, which was the bug: they only
        // write GV.ppd, so the skill never lands on ProgressionBlocker's
        // AP-authority whitelist and onSaveSave reverts it at the next save.
        // Grant skills and traits with debugGrantItem(700+id / 800+id), which
        // goes through grantItem and does the whole job.

        /** Debug-menu Stages tab. StageUnlocker only writes GV.ppd, so the field token has to be recorded too, or the field opens on the map but logic keeps it (and its stash) out. */
        public function unlockStage(stageStrId:String):void {
            _stageUnlocker.unlockStage(stageStrId);
            if (AV.sessionData != null)
                AV.sessionData.markFieldTokenHeld(stageStrId);
            _markLogicDirty();
        }

        /** Debug-menu Stages tab, mirror of unlockStage. */
        public function lockStage(stageStrId:String):void {
            _stageUnlocker.lockStage(stageStrId);
            if (AV.sessionData != null)
                AV.sessionData.clearFieldTokenHeld(stageStrId);
            _markLogicDirty();
        }

        private function _markLogicDirty():void {
            if (_fieldLogicEvaluator != null)
                _fieldLogicEvaluator.markDirty();
            if (_achievementLogicEvaluator != null)
                _achievementLogicEvaluator.markDirty();
            if (_achPanelPatcher != null)
                _achPanelPatcher.markDotsDirty();
        }

        public function isStageUnlocked(stageStrId:String):Boolean { return _stageUnlocker.isStageUnlocked(stageStrId); }

        /**
         * Debug-menu entry point: simulate AP receiving an item. Routes through
         * the same grantItem() pipeline as live AP traffic (which means the
         * receivedToast, sessionData.onItem, logic re-evaluation, and
         * offlineItemsCollector.markSeen all run, just like a real receipt).
         *
         * Idempotent per session: if the apId was already collected (whether
         * via AP or a previous debug click), this is a no-op so a check is
         * never granted twice — matching how AP only sends each item once.
         *
         * Returns true if the grant ran, false if it was skipped as duplicate.
         */
        public function debugGrantItem(apId:int):Boolean {
            if (debugIsItemCollected(apId)) {
                _logger.log(MOD_NAME, "debugGrantItem: apId=" + apId + " already collected — skipping");
                return false;
            }
            grantItem(apId);
            return true;
        }

        /**
         * Debug-menu entry point for fungible progressive items (Progressive
         * Gempouch, Progressive Stash Tile Key, ...). These are a single apId
         * added to the pool once per tile/stage, and the Nth copy unlocks the
         * Nth entry of the relevant order — so every click has to grant another
         * copy. debugGrantItem's collected-once guard is deliberately bypassed;
         * it exists for one-shot items, where a second grant would be a lie.
         */
        public function debugGrantProgressiveItem(apId:int):void {
            grantItem(apId);
        }

        /** Number of copies of apId AV.sessionData has recorded (0 if never).
         *  Backs the debug menu's progressive "N/total" readout. */
        public function debugItemCount(apId:int):int {
            return (AV.sessionData != null) ? AV.sessionData.getItemCount(apId) : 0;
        }

        /**
         * Debug-menu Skills / Traits toggle, un-grant direction.
         *
         * The grant direction is plain debugGrantItem, which routes through
         * grantItem so SessionData AND ProgressionBlocker's AP-authority
         * whitelist are updated exactly as a live receipt would. This is its
         * mirror. Both halves matter: ProgressionBlocker.onSaveSave reverts any
         * gainedSkillTome / gainedBattleTrait that isn't on that whitelist, so a
         * grant that skips it silently vanishes at the next save (entering a
         * battle, or the selector event queue draining after an XP tome) — and a
         * re-lock that skips it leaves the item in SessionData for the next
         * syncWithAP to hand straight back.
         */
        public function debugRevokeSkillOrTrait(apId:int):void {
            if (AV.sessionData != null) AV.sessionData.undoSkillOrTraitItem(apId);
            if (apId >= 700 && apId <= 723) {
                if (_progressionBlocker != null) _progressionBlocker.clearSkillGranted(apId - 700);
                _skillUnlocker.lockSkill(apId);
            } else if (apId >= 800 && apId <= 814) {
                if (_progressionBlocker != null) _progressionBlocker.clearTraitGranted(apId - 800);
                _traitUnlocker.lockBattleTrait(apId);
            } else {
                _logger.log(MOD_NAME, "debugRevokeSkillOrTrait: apId " + apId + " is not a skill or trait");
                return;
            }
            if (_fieldLogicEvaluator != null) _fieldLogicEvaluator.markDirty();
            if (_achievementLogicEvaluator != null) _achievementLogicEvaluator.markDirty();
            if (_achPanelPatcher != null) _achPanelPatcher.markDotsDirty();
        }

        /** Debug-menu Cores tab: repeatable flat shadow-core grant (not an AP
         *  item — see ShadowCoreUnlocker.grantDebugShadowCores). */
        public function debugGrantShadowCores(amount:int):void {
            _shadowCoreUnlocker.grantDebugShadowCores(amount);
        }

        /** True if AV.sessionData has recorded apId as collected (live AP
         *  receipt or a prior debugGrantItem call). */
        public function debugIsItemCollected(apId:int):Boolean {
            if (AV.sessionData == null || AV.sessionData.collectedItems == null) return false;
            return AV.sessionData.collectedItems[String(apId)] == true;
        }

        /**
         * Debug-menu "Achievements" tab: the trackable, still-missing (not yet
         * collected) achievement pool as Array of { apId, name }. Untrackables
         * and gen-excluded achievements (effort / Trial / Endurance) are always
         * filtered out by the unlocker. When onlyInLogic is true (the "Only in
         * logic" toggle, default on) achievements not yet reachable are also
         * hidden; pass false to include out-of-logic ones. Empty before AP connect.
         */
        public function getDebugAchievementPool(onlyInLogic:Boolean = true):Array {
            return (_achievementUnlocker != null) ? _achievementUnlocker.getTrackableMissingAchievements(onlyInLogic) : [];
        }

        /**
         * Debug-menu entry point: send the AP location check for an achievement
         * (releases the item behind it) WITHOUT unlocking the achievement for
         * the player in-game. Returns true if sent, false if skipped.
         */
        public function debugSendAchievementCheck(apId:int):Boolean {
            return (_achievementUnlocker != null) ? _achievementUnlocker.debugSendAchievementCheck(apId) : false;
        }

        /** Public log passthrough for UI helpers (e.g. ScrDebugOptions) that
         *  don't hold their own Logger reference. */
        public function debugLog(msg:String):void {
            if (_logger != null) _logger.log(MOD_NAME, msg);
        }

        public function getDisplayedWizardLevel():int {
            if (_levelUnlocker == null) return 1;
            return _levelUnlocker.getDisplayedWizardLevel();
        }

        /**
         * Debug-only: set total wizard level by adjusting the AP bonus.
         * Clamps so bonus never goes negative (can't reduce natural level).
         * Does NOT persist — intentionally skips onDataChanged.
         */
        public function setDebugWizardLevel(target:int):void {
            if (_levelUnlocker == null) return;
            var natural:int = _levelUnlocker.naturalWizardLevel;
            _levelUnlocker.bonusWizardLevel = Math.max(0, target - natural);
            _levelUnlocker.applyBonusLevels();
        }

        // -----------------------------------------------------------------------
        // Frame loop

        /**
         * EXIT_FRAME runs after every ENTER_FRAME handler on the display list
         * has completed (and after frame scripts), but BEFORE Flash renders
         * the frame to screen. Vanilla's redrawHighBuildings can fire inside
         * Main.doEnterFrame on level-load frames; if our ENTER_FRAME handler
         * happened to dispatch before Main's, our locked-stash overdraw would
         * be wiped by the subsequent vanilla redraw and the player would see
         * one frame of the unmodified stash. Re-applying the overdraw here
         * closes that race — we are guaranteed to run after every painter
         * but before the frame renders.
         */
        private function onExitFrame(e:Event):void
        {
            try {
                WizStashes.tickEnforceStashLock(_logger, MOD_NAME);
            } catch (err:Error) {
                _logger.log(MOD_NAME, "onExitFrame ERROR: " + err.message);
            }
        }

        private function onEnterFrame(e:Event):void
        {
            // ---------------------------------------------------------------
            // ROUTER SECTION — runs in all modes (inert, standalone, AP).
            //
            // The router watches screen transitions, hooks the mode-selector
            // interceptor while on LOADGAME, and triggers the slot-routing
            // decision when the player leaves LOADGAME with a slot picked.
            // It does NOT modify game state — just observes and dispatches.

            // Populate stage data from GV once stageCollection is ready (one-time init).
            // Read-only init of AV.stages — harmless in any mode.
            if (!_stagesPopulated && GV.stageCollection != null && GV.stageCollection.stageMetas != null)
            {
                AV.populateStages();
                _stagesPopulated = true;
            }

            _dbgFrameCounter++;

            // Track screen transitions — always.
            var screen:int = int(GV.main.currentScreen);
            if (_lastScreen == -1)
                _lastScreen = screen;
            if (screen != _lastScreen) {
                _logger.log(MOD_NAME, "Screen transition: " + _lastScreen + " → " + screen);

                // Entering MAINMENU — tear down AP if active. Also clears the
                // standalone flag so the next slot pick re-routes from scratch.
                // _deactivateApMode is idempotent: no-op when already inert.
                if (screen == ScreenId.MAINMENU) {
                    _deactivateApMode();
                }

                // Entering LOADGAME — clear pending state on the interceptor
                // (kept across modes so we re-detect slot picks cleanly).
                if (screen == ScreenId.LOADGAME) {
                    if (_modeInterceptor != null) _modeInterceptor.clearPending();
                    if (_loadSlotBadgePatch != null) _loadSlotBadgePatch.refresh();
                    _needsConnection = false;
                    if (_active) {
                        _connectionManager.disconnectAndReset();
                        if (_modButtons != null) _modButtons.removeFromSelector();
                        if (_connectionPanel != null) _connectionPanel.dismiss();
                        if (_goalManager != null) _goalManager.reset();
                        if (_achievementUnlocker != null) _achievementUnlocker.resetReportedAchievements();
                        _logger.log(MOD_NAME, "Entered LOADGAME — connection reset");
                    } else {
                        _logger.log(MOD_NAME, "Entered LOADGAME (mod inert)");
                    }
                }

                // Leaving LOADGAME with a slot picked — schedule fallback routing
                // for the next frame ONLY if the mode-selector interceptor was
                // bypassed (e.g. Continue button on a completed slot). When the
                // interceptor fires onModeIntercepted, _active or _standalone is
                // already set before the screen transitions, so we skip the
                // fallback.
                if (_lastScreen == ScreenId.LOADGAME) {
                    if (_modeInterceptor != null) _modeInterceptor.unhook();
                    if (screen != ScreenId.MAINMENU && GV.loaderSaver != null) {
                        var slotId:int = int(GV.loaderSaver.activeSlotId) + 1;
                        if (_saveManager != null) _saveManager.currentSlot = slotId;
                        if (!_active && !_standalone) {
                            // Interceptor was bypassed — do the routing decision now.
                            _needsConnection = true;
                            _logger.log(MOD_NAME, "Left LOADGAME — slot=" + slotId
                                + "  needsRouting=true (interceptor bypassed)");
                        } else if (_active && !_connectionManager.isConnected) {
                            // AP active but connection dropped — try to reconnect.
                            _needsConnection = true;
                            _connectionManager.disconnect();
                            _logger.log(MOD_NAME, "Left LOADGAME — slot=" + slotId
                                + "  needsReconnect=true");
                        } else {
                            _logger.log(MOD_NAME, "Left LOADGAME — slot=" + slotId
                                + "  mode=" + (_active ? "AP" : "standalone"));
                        }
                    }
                }

                // AP-only screen-transition handling.
                if (_active) {
                    if (screen == ScreenId.TRANS_SELECTOR_TO_INGAME1 ||
                        screen == ScreenId.TRANS_SELECTOR_TO_INGAME2 ||
                        screen == ScreenId.INGAME) {
                        _initForNewStage();
                    }
                    if (_lastScreen == ScreenId.INGAME) {
                        _resetPerLevelState("LEFT INGAME → transitioning to screen=" + screen);
                    }
                    if (_lastScreen == ScreenId.MAINMENU && screen != ScreenId.MAINMENU) {
                        if (_mainMenuUI != null) _mainMenuUI.hide();
                    }
                }

                _lastScreen = screen;
            }

            // Hook the mode-selector interceptor while on LOADGAME — ALWAYS,
            // regardless of mode. Without this, standalone-flagged slots can't
            // be detected and the empty-slot ConnectionPanel never appears.
            if (screen == ScreenId.LOADGAME && _modeInterceptor != null && !_modeInterceptor.isHooked) {
                _modeInterceptor.hook(this.stage);
            }

            // Quarantine vanilla save backups when the player deletes a slot,
            // so the slot doesn't resurrect on next launch.
            if (screen == ScreenId.LOADGAME && _saveSlotDeleteFix != null) {
                _saveSlotDeleteFix.onLoadGameFrame();
            }

            // Restyle AP slot badges (server:port - name, one-line fields) so
            // players running several asyncs can tell their slots apart.
            if (screen == ScreenId.LOADGAME && _loadSlotBadgePatch != null) {
                _loadSlotBadgePatch.onLoadGameFrame();
            }

            // Routing trigger — fires once after the player leaves LOADGAME
            // with a chosen slot. startConnectionForSlot inspects the slot
            // file and either activates AP, enters standalone, or shows
            // the ConnectionPanel.
            if (_needsConnection && this.stage != null) {
                _needsConnection = false;
                startConnectionForSlot();
            }

            // Main menu overlay — version label + changelog button. Shown
            // whenever the player is on MAINMENU regardless of AP/standalone
            // state, so the changelog and update badge are always reachable.
            // (Note: ScrSlotSettings/ScrDebugOptions UI live behind the AP
            // gate below — they only make sense when connected.)
            var onMainMenu:Boolean = int(GV.main.currentScreen) == ScreenId.MAINMENU;
            if (_mainMenuUI != null) {
                if (!_mainMenuUI.isShowing && onMainMenu && this.stage != null) {
                    _mainMenuUI.show(VERSION, APWORLD_VERSION, RELEASE_CHANNEL);
                }
                if (_mainMenuUI.isShowing) {
                    _mainMenuUI.onFrame();
                    if (!onMainMenu)
                        _mainMenuUI.hide();
                }
            }

            // ===============================================================
            // AP-MODE GATE — everything below runs only when AP is active.
            // Standalone slots return here, leaving the game fully vanilla.
            if (!_active) return;
            // ===============================================================

            // Add UI panels to stage lazily (now safe — only AP mode reaches here).
            if (!_systemToastOnStage && _systemToast != null && this.stage != null) {
                this.stage.addChild(_systemToast);
                _systemToastOnStage = true;
                positionSystemToast();
                this.stage.addEventListener(Event.RESIZE, onStageResize, false, 0, true);
            }
            if (!_receivedToastOnStage && _receivedToast != null && this.stage != null) {
                this.stage.addChild(_receivedToast);
                _receivedToastOnStage = true;
            }
            if (!_messageLogOnStage && _messageLogPanel != null && this.stage != null) {
                this.stage.addChild(_messageLogPanel);
                _messageLogOnStage = true;
            }
            // The log now carries the whole multiworld feed, so entries are
            // buffered and written one batch per frame instead of one file open
            // per message.
            if (_messageLog != null) _messageLog.flushPending();
            if (!_disconnectPanelOnStage && _disconnectPanel != null && this.stage != null) {
                this.stage.addChild(_disconnectPanel);
                _disconnectPanelOnStage = true;
                _disconnectPanel.visible = false;
                _disconnectPanel.positionAtBottom(this.stage.stageWidth, this.stage.stageHeight);
            }
            // Keep received toast horizontally centered as panelWidth may change each item.
            if (_receivedToastOnStage && _receivedToast != null && _receivedToast.alpha > 0) {
                positionReceivedToast();
            }

            // Offline items grid — show pending items when player reaches the
            // world map (SELECTOR). Tick the open panel so its scroll +
            // staggered icon reveal animations advance.
            if (_offlineItemsCollector != null) {
                _offlineItemsCollector.tick(this.stage);
            }
            if (_offlineItemsPanel != null && _offlineItemsPanel.isShowing) {
                _offlineItemsPanel.doEnterFrame();
            }

            // Register the debug hotkey once the stage exists.
            if (!_keyListenerAdded && this.stage != null) {
                this.stage.addEventListener(KeyboardEvent.KEY_DOWN, onKeyDown, false, 0, true);
                _keyListenerAdded = true;
            }

            // Sweep opened wizard stashes so gems stop targeting their tile
            // after the AP check is collected. See WizStashes.tickClearOpened.
            WizStashes.tickClearOpened(_logger, MOD_NAME);

            // Per-stage stash gating: shield-spike locked stashes and overlay
            // a padlock above each one until the unlock item arrives.
            WizStashes.tickEnforceStashLock(_logger, MOD_NAME);

            // Append "Locked — requires Wizard Stash {strId} Key" to the
            // hover tooltip when the player is hovering a locked stash.
            WizStashes.tickStashLockTooltip(_logger, MOD_NAME);

            // Suppress all dropicons mid-battle. When drops are cleared, start a
            // short countdown so late-arriving async PrintJSON packets are included.
            if (_progressionBlocker != null && _progressionBlocker.tickDropIcons()) {
                _levelEndCountdown = 120;
            }

            // After the countdown expires, log session drops and inject AP drop icons.
            if (_levelEndCountdown > 0) {
                _levelEndCountdown--;
                if (_levelEndCountdown == 0) {
                    _logger.log(MOD_NAME, "=== AP items sent this level: " + _sessionDrops.length + " ===");
                    for (var sd:int = 0; sd < _sessionDrops.length; sd++) {
                        var sdEntry:Object = _sessionDrops[sd];
                        _logger.log(MOD_NAME, "  [" + sd + "] " + sdEntry.name + " (apId=" + sdEntry.apId + ")");
                    }
                    _logger.log(MOD_NAME, "=== end ===");
                    _injectApDropIcons();
                    _sessionDrops = [];
                    _sessionGrantedFragments = [];
                    _sessionFieldStageProgressiveUnlocks = [];
                    _sessionStashStageProgressiveUnlocks = [];
                    _sessionExcludedAchievementGameIds = [];
                    _levelEndCountdown = -1;

                    // Stage XP just settled — push the snapshot to AP
                    // DataStorage so a future fresh-save player can restore
                    // it. pushIfChanged hashes the payload, so no-op when
                    // XP didn't actually improve.
                    if (_apStateSync != null) _apStateSync.pushIfChanged();
                }
            }

            // Poll the goal manager every frame so mid-battle goals (e.g. Swarm
            // Queen kill on K4) fire as soon as the condition is met, not only
            // on the next save event. No-ops once the goal has been sent.
            if (_goalManager != null) _goalManager.check();

            // Detect and report achievements every 30 frames
            if (_dbgFrameCounter % 30 == 0) {
                _achievementUnlocker.detectAndReport();
            }

            // Detect in-place level restart from the outcome panel's Retry button
            // (vanilla IngameInputHandler2.ehOutcomePanelBtnRetryUp calls
            // initializer.setScene1 without changing currentScreen). The screen-
            // transition cleanup above never fires in that case, so stale per-level
            // state (_apIconsInjected, _sessionDrops, _levelEndCountdown) carries
            // into the next end-of-level and suppresses AP drop-icon injection —
            // the player sees vanilla achievement icons instead.
            if (screen == ScreenId.INGAME && GV.ingameCore != null) {
                var status:int = int(GV.ingameCore.ingameStatus);
                if (_lastIngameStatus != -1
                        && status != _lastIngameStatus
                        && status == IngameStatus.PLAYING
                        && _isGameOverPanelStatus(_lastIngameStatus)) {
                    _resetPerLevelState("In-place restart detected (status "
                        + _lastIngameStatus + " → PLAYING)");
                    _initForNewStage();
                }
                // Outcome panel just appeared (transition INTO a gameover
                // substate). IngameEnding commits stageHighestXpsJourney
                // before the panel shows, so the just-cleared stage's
                // Journey/Stash locations are already scannable here. Send
                // their checks now instead of waiting for the end-of-
                // animation SAVE_SAVE — otherwise the field-hover tooltip
                // keeps rendering the pre-battle "in logic" state during the
                // whole map XP tally. checkCompletedLocations no-ops on
                // defeat (isBattleWon guard) and the later save re-call is
                // idempotent (already-sent ids are gone from missing).
                if (_lastIngameStatus != -1
                        && !_isGameOverPanelStatus(_lastIngameStatus)
                        && _isGameOverPanelStatus(status)) {
                    _connectionManager.checkCompletedLocations();
                    // Record the Journey battle outcome for the Stats tab. Fires
                    // once per outcome (edge-guarded). _currentBattleStrId is only
                    // set for a Journey battle whose waves started.
                    if (_active && _currentBattleStrId != null && _saveManager != null) {
                        if (_battleWasWon()) _saveManager.recordStageWin(_currentBattleStrId);
                        else                 _saveManager.recordStageLoss(_currentBattleStrId);
                    }
                }
                _lastIngameStatus = status;
            } else {
                _lastIngameStatus = -1;
            }

            // Prevent the game from auto-launching W1 on new game.
            // startNewGame2() sets willStartNewGame=true, which makes
            // LoaderSaver bypass the selector and jump straight into W1.
            // We clear it so the player lands on the selector and can
            // choose their starting level from the unlocked stages.
            if (GV.loaderSaver != null && GV.loaderSaver.willStartNewGame) {
                GV.loaderSaver.willStartNewGame = false;
                if (GV.ingameCore != null) {
                    GV.ingameCore.isFirstStageFirstTime = false;
                }
                _logger.log(MOD_NAME,
                    "Cleared willStartNewGame — player will land on selector");
            }

            // DeathLink: detect player death (send) and drain punishment queue (receive).
            if (screen == ScreenId.INGAME) {
                _deathLinkHandler.checkForDeath();
                _deathLinkHandler.checkQueue();
                // AP stats: tally one attempt per Journey battle instance.
                if (_active && !_attemptCounted) _tryRecordAttempt();
            }

            // Inject skill gems for first-play stages (every frame until done once).
            // GemPouchSuppressor MUST run after FirstPlayBypass — the latter
            // adds skill-unlock gems back, the former wipes them when the
            // current stage's Gempouch is missing.
            if (screen == ScreenId.INGAME) {
                // Difficulty-scaled battle XP (base of the traits multiplier).
                DifficultyXpScaler.apply();
                // Keep the world-map icon-tooltip preview off the battle screen.
                if (_iconTooltipPreview != null) _iconTooltipPreview.hide();
                _firstPlayBypass.onIngameFrame();
                _gemPouchSuppressor.onIngameFrame();
                _hollowGemInjector.onIngameFrame();
                _frostbornFreeBuildings.onIngameFrame();
                _earlyExitOutcome.tryAttach();
                _victoryRestartButton.tryAttach();
                _retryButtonSkillPointsRefresh.tryAttach();
                _wavePrePatcher.applyIfReady();
                _linkedWaveEarlyCredit.onIngameFrame();
                _extraShadowCorePerWave.onIngameFrame();
                // Unlock the "keep the orb intact for N waves" achievements at
                // the stated wave count (vanilla's -1 counter base makes them
                // require N+1). AP-only so a standalone battle stays vanilla.
                if (_active && _orbIntactWaveFix != null) _orbIntactWaveFix.onIngameFrame();
                _ritualSpawnPatcher.applyIfReady();
                if (_achPanelPatcher != null) _achPanelPatcher.onIngameFrame();
            }


            // Apply any sync that was deferred because GV.ppd was null at connect time.
            if (_pendingSyncItems != null && GV.ppd != null) {
                syncWithAP(_pendingSyncItems);
            }

            // Reconcile stage lock state whenever a new ppd is detected
            // (new game or slot change).  syncWithAP only runs once at
            // connect time; if a new ppd is created after that the game
            // pre-unlocks W1 (PlayerProgressData.as:155) and we need to
            // lock it again if W1 isn't the chosen starting stage.
            if (_connectionManager.isConnected
                    && GV.ppd != null
                    && GV.stageCollection != null
                    && GV.ppd !== _lastPpd) {
                _lastPpd = GV.ppd;
                var stageChanges:int = _syncStageLockState();
                if (stageChanges > 0) {
                    _logger.log(MOD_NAME, "stage lock state reconciled on ppd change: "
                        + stageChanges + " changes");
                }
            }

            // Gate: wait until the selector and its async tile generation are fully ready.
            if (GV.ppd == null
                    || GV.selectorCore == null
                    || GV.selectorCore.renderer == null
                    || GV.selectorCore.mapTiles == null) {
                _mapTilesUnlocked = false;
                return;
            }

            _levelUnlocker.renderXpBarIfDirty();

            var mc:* = GV.selectorCore.mc;
            if (mc == null) return;

            // Sync tile visibility once per selector session.
            if (!_mapTilesUnlocked) {
                _stageUnlocker.syncMapTilesWithStages();
                _stageUnlocker.refreshMapTiles();
                _mapTilesUnlocked = true;
            }

            _stageUnlocker.enforceFullWorldScrollLimits();

            if (mc.btnTutorial == null) return;

            if (!_modButtons.selectorAdded) {
                if (mc.btnSkills == null || mc.btnTalisman == null) return;
                _modButtons.showOnSelector(mc);
            }

            try {
                if (_firstPlayBypass != null) _firstPlayBypass.onSelectorFrame(mc);

                // Difficulty-scaled XP base, so the pre-battle traits-multiplier
                // display reflects it too (recomputed after the game rebuilds it).
                DifficultyXpScaler.apply();

                // In-game tracker: recolor stage lights based on logic state.
                if (_stageTinter != null) _stageTinter.apply(mc);
                // While the Slot Settings window is up (a modal overlay) the
                // field tokens underneath keep firing hover events, so the
                // custom replacement panel (_iconTooltipPreview) would still pop
                // up behind/over it. Force it off while it's open: hide() the
                // custom panel so it dismisses immediately.
                var settingsOpen:Boolean =
                        (_slotSettings != null && _slotSettings.isOpen);
                // Custom icon-based field tooltip (replaces the vanilla one on the map).
                if (_iconTooltipPreview != null) {
                    if (settingsOpen)
                        _iconTooltipPreview.hide();
                    else
                        _iconTooltipPreview.onSelectorFrame(mc);
                }
                if (_skillsTooltipOverlay != null) _skillsTooltipOverlay.onSelectorFrame();
                if (_skillTypeTooltipOverlay != null) _skillTypeTooltipOverlay.onSelectorFrame();

                // Achievement panel patcher — idempotent once patched.
                if (_achPanelPatcher != null) {
                    var wasPatched:Boolean = _achPanelPatcher.patched;
                    _achPanelPatcher.tryPatch();
                    if (!wasPatched && _achPanelPatcher.patched && _achievementLogicEvaluator != null) {
                        // First successful patch: populate filterFlags before the panel opens.
                        _achPanelPatcher.updateExcluded(_achievementLogicEvaluator.getExcludedAchApIds());
                        _achPanelPatcher.updateEffortExcluded(_achievementLogicEvaluator.getEffortExcludedAchApIds(), _achievementLogicEvaluator.getMaxEffortLabel());
                        _achPanelPatcher.updateLogicFlags(_achievementLogicEvaluator.getInLogicAchApIds());
                        _achPanelPatcher.updateDots(_achievementLogicEvaluator.getRequirementsMetApIds());
                    }
                    if (GV.selectorCore != null) {
                        _achPanelPatcher.patchResetButton(GV.selectorCore.pnlAchievements);
                        _achPanelPatcher.onSelectorFrame(GV.selectorCore.pnlAchievements);
                    }
                }

                // "Archipelago" tab on the Stats panel — AP-only (never touches a
                // standalone save's stats screen). Idempotent inject + selection sync.
                // Gated off while the tab is incomplete (see SHOW_AP_STATS_TAB).
                if (SHOW_AP_STATS_TAB && _active && _apStatsTab != null
                        && GV.selectorCore != null && GV.selectorCore.pnlStats != null) {
                    _apStatsTab.onSelectorFrame(GV.selectorCore.pnlStats);
                }
            } catch (e:Error) {
                _logger.log(MOD_NAME, "selectorFrame error: " + e.message);
            }

            // Refresh achievement-in-logic list before the buttons read it.
            // _recompute is dirty-flag guarded, so this is cheap once stable.
            if (_achievementLogicEvaluator != null) {
                _achievementLogicEvaluator.getInLogicAchApIds();
            }

            // Buttons: sync X positions, update fields-in-logic label + hover + pan.
            _modButtons.onSelectorFrame(mc);

            if (_debugOptions != null && _debugOptions.isOpen) {
                _debugOptions.doEnterFrame();
            }
            if (_gameElements != null && _gameElements.isOpen) {
                _gameElements.doEnterFrame();
            }
            if (_slotSettings != null && _slotSettings.isOpen) {
                _slotSettings.doEnterFrame();
            }

            // AP Shop: injects its talisman-screen button + drives the hover popup.
            if (_talismanShop != null) {
                try { _talismanShop.onSelectorFrame(); }
                catch (eShop:Error) { _logger.log(MOD_NAME, "talismanShop error: " + eShop.message); }
            }

            // Mark AP-sourced fragments in their hover tooltip. Only while an AP
            // session is active so it never touches a standalone slot's tooltips,
            // and not while the AP Shop popup is up (it owns its own tooltips).
            if (_active && _talismanFragmentTooltip != null
                    && (_talismanShop == null || !_talismanShop.isOpen)) {
                try { _talismanFragmentTooltip.onSelectorFrame(); }
                catch (eTft:Error) { _logger.log(MOD_NAME, "talismanFragmentTooltip error: " + eTft.message); }
            }
        }

        // -----------------------------------------------------------------------
        // Toast positioning

        private function positionSystemToast():void {
            if (_systemToast == null || this.stage == null) return;
            var gameRoot:* = this.stage.getChildAt(0);
            _systemToast.x = gameRoot.x + TOAST_OFFSET_X * gameRoot.scaleX;
            _systemToast.y = gameRoot.y + TOAST_OFFSET_Y * gameRoot.scaleY;
        }

        private function positionReceivedToast():void {
            if (_receivedToast == null || this.stage == null) return;
            var gameRoot:* = this.stage.getChildAt(0);
            // Use stageWidth for centering — gameRoot.width fluctuates with animated content.
            _receivedToast.x = this.stage.stageWidth * 0.5 - _receivedToast.panelWidth * 0.5;
            _receivedToast.y = gameRoot.y + ITEM_TOAST_OFFSET_Y * gameRoot.scaleY;
        }

        private function onStageResize(e:Event):void {
            positionSystemToast();
            positionReceivedToast();
            if (_messageLogPanel != null && _messageLogPanel.isOpen && this.stage != null) {
                _messageLogPanel.resize(this.stage.stageWidth, this.stage.stageHeight);
            }
            if (_disconnectPanel != null && this.stage != null) {
                _disconnectPanel.positionAtBottom(this.stage.stageWidth, this.stage.stageHeight);
            }
            // SlotSettings panel is attached to GV.main, no resize handling needed.
        }

        /** Open (or refresh) the changelog panel. Only valid on the main menu. */
        private function openChangelog():void {
            if (int(GV.main.currentScreen) != ScreenId.MAINMENU) return;
            _mainMenuUI.openChangelog();
        }

        /** Open (or refresh) the credits panel. Only valid on the main menu. */
        private function openCredits():void {
            if (int(GV.main.currentScreen) != ScreenId.MAINMENU) return;
            _mainMenuUI.openCredits();
        }


        // -----------------------------------------------------------------------
        // Debug hotkey

        private function onKeyDown(e:KeyboardEvent):void {
            // Backtick / tilde (keyCode 192) — toggle message log
            if (e.keyCode == 192 && !e.ctrlKey && !e.shiftKey && !e.altKey) {
                if (_messageLogPanel != null && this.stage != null) {
                    _messageLogPanel.toggle(this.stage.stageWidth, this.stage.stageHeight);
                    if (_messageLogPanel.isOpen && _messageLogPanel.parent == this.stage) {
                        this.stage.setChildIndex(_messageLogPanel, this.stage.numChildren - 1);
                    }
                }
                return;
            }
        }

        /**
         * Message-log panel input — forwards the typed line to Archipelago as a
         * Say packet. Server commands (`!hint <item>`, `!help`) travel the same
         * way; the server answers with PrintJSON, which lands back in the log.
         */
        private function onChatSubmit(text:String):void {
            if (_connectionManager == null || !_connectionManager.isConnected) {
                if (_messageLog != null)
                    _messageLog.add("Not connected to Archipelago - message not sent", 0xFFAA44, MessageLog.SOURCE_SYSTEM);
                return;
            }
            _connectionManager.sendChat(text);
        }

        private function _toggleDebugOptions():void {
            if (_debugOptions == null) return;
            if (_debugOptions.isOpen) {
                _debugOptions.close();
            } else {
                _debugOptions.open();
            }
        }

        private function _toggleGameElements():void {
            if (_gameElements == null) return;
            if (_gameElements.isOpen) {
                _gameElements.close();
            } else {
                _gameElements.open();
            }
        }

        // -----------------------------------------------------------------------
        // Startup patches

        private function patchWizStashModes():void {
            WizStashes.apply(_logger, MOD_NAME);
        }

        // -----------------------------------------------------------------------
        // Tutorials

        private function skipAllTutorials():void {
            try {
                if (GV.ppd == null || GV.main == null) return;
                var pages:Array = GV.ppd.gainedTutorialPages;
                for (var i:int = 0; i < pages.length; i++) {
                    pages[i] = true;
                }
                GV.main.ctrlTutorPanels.dismissAllTutorsInQueue();
                if (GV.ingameCore != null) {
                    GV.ingameCore.isFirstStageFirstTime      = false;
                    GV.ingameCore.isFirstStageTutorialRunning = false;
                }
                _logger.log(MOD_NAME, "Tutorials skipped");
            } catch (err:Error) {
                _logger.log(MOD_NAME, "skipAllTutorials error: " + err.message);
            }
            _stageUnlocker.logStageEntered(_saveManager.currentSlot);
        }

        // -----------------------------------------------------------------------
        // ModeSelectorInterceptor callbacks

        private function onModeIntercepted(slotId:int, pendingBtn:*, pendingTarget:*):void {
            _saveManager.currentSlot = slotId;
            if (_disconnectPanel != null && _disconnectPanel.isShowing) {
                _systemToast.addMessage("Reconnect to Archipelago before starting a level", 0xFFFF8844);
                _modeInterceptor.clearPending();
                return;
            }
            startConnectionForSlot();
        }

        private function onSlotDeleteWarning(slotId:int):void {
            // Standalone slots have no Archipelago goal — skip the completion warning.
            if (_saveManager.isSlotStandalone(slotId)) return;
            if (!_saveManager.isSlotCompleted(slotId)) {
                _systemToast.addMessage("Warning: slot " + slotId + " is not yet completed. Deleting will lose most of your progress. Press D to confirm.", 0xFFFF8844);
            }
        }

        private function onSlotDeleteConfirmed(slotId:int):void {
            _saveManager.deleteSlot(slotId);
        }

        // -----------------------------------------------------------------------
        // Connection

        /**
         * Routing entry point — called once after the player leaves LOADGAME
         * with a slot picked. Inspects the slot file (cheap, no subsystem
         * side effects) and routes to one of three paths:
         *
         *   1. Standalone slot       → _enterStandaloneMode (mod stays inert)
         *   2. Slot with AP credentials → _activateApMode + auto-reconnect
         *   3. Empty slot            → show ConnectionPanel for the choice
         *
         * Path 3 stays inert until the player picks a button on the panel.
         */
        private function startConnectionForSlot():void {
            var slotId:int = (_saveManager != null) ? _saveManager.currentSlot : -1;
            if (slotId <= 0) {
                _logger.log(MOD_NAME, "startConnectionForSlot: invalid slotId");
                return;
            }

            // PATH 1: Standalone slot — stay inert.
            if (_fileHandler.isSlotStandalone(slotId)) {
                _enterStandaloneMode();
                _logger.log(MOD_NAME, "Standalone slot — skipping AP, slot=" + slotId);
                if (_modeInterceptor != null) _modeInterceptor.redispatchPendingClick();
                return;
            }

            // PATH 2: AP credentials saved — activate and auto-reconnect.
            if (_fileHandler.slotHasApCredentials(slotId)) {
                _activateApMode();
                _saveManager.loadSlotData(slotId);
                _loadSeenOfflineApIdsIntoCollector();
                _messageLog.init(_fileHandler, slotId);
                _logger.log(MOD_NAME, "Auto-connecting slot=" + slotId
                    + "  host=" + _connectionManager.apHost
                    + "  apSlot=" + _connectionManager.apSlot);
                _connectionManager.saveSlot = slotId;
                _connectionManager.connect(
                    _connectionManager.apHost,
                    _connectionManager.apPort,
                    _connectionManager.apSlot,
                    _connectionManager.apPassword);
                return;
            }

            // PATH 3: Empty slot — load defaults so SaveManager knows the slot,
            // then show the ConnectionPanel. Mod stays inert; activation happens
            // only if the player picks Connect (Solo persists standalone=true and
            // stays inert).
            _saveManager.loadSlotData(slotId);
            _messageLog.init(_fileHandler, slotId);
            ensureConnectionOverlay();
        }

        private function ensureConnectionOverlay():void {
            if (_connectionPanel == null) {
                _connectionPanel = new ConnectionPanel();
                _logger.log(MOD_NAME, "ConnectionPanel created");
            }
            _connectionPanel.onConnect    = onConnectionPanelConnect;
            _connectionPanel.onCancel     = onConnectionPanelCancel;
            _connectionPanel.onStandalone = onConnectionPanelStandalone;
            _connectionPanel.prefill(
                _connectionManager.apHost,
                _connectionManager.apPort,
                _connectionManager.apSlot,
                _connectionManager.apPassword
            );
            // The standalone choice exists only for a slot that has never connected.
            // Credentials are persisted on the first successful connect, so a slot that has them was started as an AP save and must stay one: a reconnect after a port change (PATH 2 auto-connect failing into onConnectionError) only offers Connect / Cancel.
            var allowStandalone:Boolean = !_fileHandler.slotHasApCredentials(_saveManager.currentSlot);
            _connectionPanel.setStandaloneAllowed(allowStandalone);
            if (!_connectionPanel.isShowing) {
                _connectionPanel.showWithOverlay(this.stage, _systemToast, _messageLogPanel);
                _logger.log(MOD_NAME, "Connection overlay shown  standaloneAllowed=" + allowStandalone);
            }
        }

        private function onConnectionPanelConnect(host:String, port:int,
                                                   slot:String, password:String):void {
            _logger.log(MOD_NAME, "PLAYER_SUBMITTED_CONNECTION host=" + host
                + "  port=" + port + "  slot=" + slot
                + "  hasPassword=" + (password.length > 0));
            // Player committed to AP — activate the mod for this session.
            _activateApMode();
            _loadSeenOfflineApIdsIntoCollector();
            _connectionManager.saveSlot = _saveManager.currentSlot;
            _connectionManager.connect(host, port, slot, password);
        }

        private function onConnectionPanelCancel():void {
            if (_connectionPanel != null) _connectionPanel.dismiss();
            _modeInterceptor.clearPending();
        }

        private function onConnectionPanelStandalone():void {
            // Persist the standalone flag to the slot file so this slot stays
            // inert across future loads. saveSlotData reads _connectionManager
            // fields (default empty) plus standalone=true — fine for an empty slot.
            _saveManager.standalone = true;
            _saveManager.saveSlotData();
            // Mod stays inert; no activation needed.
            _enterStandaloneMode();
            if (_connectionPanel != null) _connectionPanel.dismiss();
            _logger.log(MOD_NAME, "PLAYER_CHOSE_STANDALONE slot=" + _saveManager.currentSlot);
            _modeInterceptor.redispatchPendingClick();
        }

        // -----------------------------------------------------------------------
        // ConnectionManager callbacks

        private function onApConnected(p:Object):void
        {
            _needsConnection = false;

            // Kick off the DataStorage fetch immediately. The Retrieved
            // response will land async; syncWithAP picks up pendingState
            // when it runs, or the onDataStorageRetrieved handler applies
            // late if Retrieved arrives after sync.
            if (_apStateSync != null) {
                _apStateSync.reset();
                _apStateSync.requestState();
            }

            // Ask AP whether we've already published the free L5 skill hints
            // for this slot. The server tracks all hints under
            // _read_hints_{team}_{slot}; if any of our 4 skill item ids appear
            // there already we suppress the re-send. Response parsed in the
            // onDataStorageRetrieved handler.
            _connectionManager.sendDataStorageGet([_l5HintsStorageKey()]);

            // Load server data from JSON files (itemdata.json for AP ID mappings, logic.json for rules).
            AV.loadServerDataFromJSON();

            // Populate slot_data maps from the Connected packet (loadServerDataFromJSON
            // resets them to {} and the embedded itemdata.json doesn't fill these).
            AV.serverData.tokenMap           = _connectionManager.tokenMap;
            AV.serverData.shadowCoreMap      = _connectionManager.shadowCoreMap;
            AV.serverData.shadowCoreNameMap  = _connectionManager.shadowCoreNameMap;
            AV.serverData.talismanNameMap    = _connectionManager.talismanNameMap;
            AV.serverData.talismanChargeMap  = _connectionManager.talismanChargeMap;
            AV.serverData.wizStashTalData    = _connectionManager.wizStashTalData;

            // Reset + configure the in-game tracker from slot_data.  Must happen
            // BEFORE syncWithAP (which will populate session data via onItem).
            AV.sessionData.reset();
            if (p.slot_data != null) {
                AV.sessionData.configure(
                    AV.serverData.tokenMap,
                    p.slot_data.skill_categories
                );
                _fieldLogicEvaluator.configure(
                    AV.serverData.stageSkills,
                    AV.serverData.stageRequirements,
                    AV.serverData.matchingTalismans,
                    AV.serverData.freeStages
                );
                _fieldLogicEvaluator.setStageElements(
                    p.slot_data.stage_elements,
                    p.slot_data.stage_monsters
                );
                _achievementLogicEvaluator.configure(_fieldLogicEvaluator, _logicEvaluator);
                // Diagnostic: AchievementUnlocker uses this to toast on
                // achievement unlocks that AP didn't consider in logic, so
                // the player can spot mis-calibrated requirements.
                _achievementUnlocker.setAchievementLogicEvaluator(_achievementLogicEvaluator);
                _logger.log(MOD_NAME, "  tracker configured — logic_rules_version="
                    + p.slot_data.logic_rules_version);
                _ritualSpawnPatcher.configure(_fieldLogicEvaluator);
            }
            _firstPlayBypass.configure(AV.serverData.serverOptions.disable_endurance, AV.serverData.serverOptions.disable_trial, AV.serverData.freeStages);
            _wavePrePatcher.configure(
                AV.serverData.serverOptions.enemyMultipliers.hp,
                AV.serverData.serverOptions.enemyMultipliers.armor,
                AV.serverData.serverOptions.enemyMultipliers.shield,
                AV.serverData.serverOptions.enemyMultipliers.waves,
                AV.serverData.serverOptions.enemyMultipliers.extraWaves
            );

            try {

                _logger.log(MOD_NAME, "onApConnected: saving and loading slot data");
                // Persist credentials before loadSlotData resets them via resetSettings().
                // Without this, first-time connection data is never written to the slot file.
                _saveManager.saveSlotData();
                _saveManager.loadSlotData(_saveManager.currentSlot);
                _loadSeenOfflineApIdsIntoCollector();
                _levelUnlocker.applyBonusLevels();
            } catch (e:Error) {
                _logger.log(MOD_NAME, "ERROR in loadSlotData: " + e.message);
            }

            _levelUnlocker.configure(
                AV.serverData.serverOptions.tomeXpLevels.tattered,
                AV.serverData.serverOptions.tomeXpLevels.worn,
                AV.serverData.serverOptions.tomeXpLevels.ancient,
                AV.serverData.serverOptions.startingWizardLevel
            );
            _talismanUnlocker.setTalismanMap(AV.serverData.talismanMap);
            _talismanUnlocker.setTalismanNameMap(AV.serverData.talismanNameMap);
            _shadowCoreUnlocker.setShadowCoreMap(AV.serverData.shadowCoreMap);
            _shadowCoreUnlocker.setShadowCoreNameMap(AV.serverData.shadowCoreNameMap);
            if (_progressionBlocker != null) {
                _progressionBlocker.setWizStashTalData(AV.serverData.wizStashTalData);
            }

            _goalManager.configure(
                AV.serverData.serverOptions.goal,
                AV.serverData.serverOptions.fieldsRequiredCount);

            // DeathLink: pull punishment / grace / cooldown from slot_data,
            // and seed the enabled flag from the yaml death_link option on
            // every connect. The in-game toggle remains a session-level
            // override — re-connecting reasserts the yaml default.
            if (p.slot_data != null) {
                _deathLinkHandler.configure(p.slot_data);
                _saveManager.deathLinkEnabled = AV.serverData.serverOptions.deathLinkEnabled;
                _saveManager.saveSlotData();
                _deathLinkHandler.enabled = _saveManager.deathLinkEnabled;
                _connectionManager.sendConnectUpdate(
                    _saveManager.deathLinkEnabled ? ["DeathLink"] : []);
            }

            if (_saveManager.slotCompleted) {
                _goalManager.markAlreadyCompleted();
            }
            // Note: we do NOT call _goalManager.check() here because GV.ppd
            // may still hold data from a previously loaded save slot.
            // The onSaveSave hook will catch a legitimate victory.
            if (_slotSettings != null) _slotSettings.configure(_connectionManager, _deathLinkHandler);
            if (_modButtons != null) _modButtons.settingsVisible = true;

            if (_connectionPanel != null) _connectionPanel.dismiss();
            hideDisconnectPanel();
            _modeInterceptor.redispatchPendingClick();

            // Pre-seed `starting_overcrowd` into sessionData BEFORE the first
            // in-logic computation. syncWithAP's own materialization (and its
            // sessionData.reset()) runs later when ReceivedItems lands; until
            // then the panel computes inLogic from whatever's in sessionData
            // right now. Without this seed, achievements gated on `tOvercrowd`
            // or `battleTraits:N` flicker out-of-logic on first paint even
            // though Overcrowd is starting inventory. Idempotent — if the
            // restored snapshot already has 803, hasItem() short-circuits.
            if (AV.serverData != null
                    && AV.serverData.serverOptions != null
                    && AV.serverData.serverOptions.startingOvercrowd
                    && AV.sessionData != null
                    && !AV.sessionData.hasItem(803)) {
                AV.sessionData.onItem(803);
                if (_fieldLogicEvaluator != null) _fieldLogicEvaluator.markDirty();
                if (_achievementLogicEvaluator != null) _achievementLogicEvaluator.markDirty();
            }

            if (_achPanelPatcher != null && _achievementLogicEvaluator != null) {
                _achPanelPatcher.updateExcluded(_achievementLogicEvaluator.getExcludedAchApIds());
                _achPanelPatcher.updateEffortExcluded(_achievementLogicEvaluator.getEffortExcludedAchApIds(), _achievementLogicEvaluator.getMaxEffortLabel());
                _achPanelPatcher.updateLogicFlags(_achievementLogicEvaluator.getInLogicAchApIds());
                _achPanelPatcher.updateDots(_achievementLogicEvaluator.getRequirementsMetApIds());
                _achPanelPatcher.refreshIfActive();
            }
        }

        /**
         * Per-stage init that must run when the player begins (or restarts) a level.
         * Fires both on screen-transition into INGAME and on in-place restart from
         * the outcome panel's Retry button.
         */
        private function _initForNewStage():void {
            // New battle instance (fresh entry or in-place retry): re-arm the
            // attempt latch and drop the prior battle's stage attribution.
            _attemptCounted     = false;
            _currentBattleStrId = null;
            skipAllTutorials();
            _deathLinkHandler.resetForNewStage();
            _wavePrePatcher.resetForNewStage();
            _linkedWaveEarlyCredit.resetForNewStage();
            _extraShadowCorePerWave.resetForNewStage();
            _ritualSpawnPatcher.resetForNewStage();
            _startingGemSuppressor.applyIfReady();
            // Refresh achievement-panel pips so they're current even if the
            // player never opens the panel (covers in-place retry too).
            _refreshAchievementPanel();
        }

        /**
         * Per-level cleanup — clears session drops, resets the AP-icon-injection
         * flag, and re-arms the patches that latch on first apply during a level.
         * Fires both on screen-transition out of INGAME and on in-place restart
         * from the outcome panel's Retry button (which keeps currentScreen=INGAME
         * but starts a fresh attempt via initializer.setScene1).
         */
        private function _resetPerLevelState(reason:String):void {
            _firstPlayBypass.resetIngame();
            _frostbornFreeBuildings.resetIngame();
            _gemPouchSuppressor.resetIngame();
            _hollowGemInjector.resetIngame();
            _startingGemSuppressor.resetForNewStage();
            // Left the battle — drop stage attribution so post-battle achievement
            // checks aren't miscredited to it.
            _attemptCounted     = false;
            _currentBattleStrId = null;
            _logger.log(MOD_NAME, reason);
            _logger.log(MOD_NAME, "=== AP items received this level: " + _sessionDrops.length + " ===");
            for (var sd:int = 0; sd < _sessionDrops.length; sd++) {
                var sdEntry:Object = _sessionDrops[sd];
                _logger.log(MOD_NAME, "  [" + sd + "] " + sdEntry.name + " (apId=" + sdEntry.apId + ")");
            }
            _logger.log(MOD_NAME, "=== end of AP items list ===");
            _sessionDrops = [];
            _sessionGrantedFragments = [];
            _sessionFieldStageProgressiveUnlocks = [];
            _sessionStashStageProgressiveUnlocks = [];
            _sessionExcludedAchievementGameIds = [];
            _levelEndCountdown = -1;
            if (_progressionBlocker != null) _progressionBlocker.resetApIconsState();
        }

        /** True for any of the GAMEOVER_PANEL_* outcome-panel substates. */
        private function _isGameOverPanelStatus(s:int):Boolean {
            return s == IngameStatus.GAMEOVER_PANEL_APPEARING
                || s == IngameStatus.GAMEOVER_PANEL_STATS_ROLLING
                || s == IngameStatus.GAMEOVER_PANEL_DROPS_LISTING
                || s == IngameStatus.GAMEOVER_PANEL_SHOWING_IDLE
                || s == IngameStatus.GAMEOVER_PANEL_DISAPPEARING;
        }

        /**
         * Refresh the achievement panel logic state.
         * Called as `_achievementUnlocker.onChecked` after any achievement location
         * check is sent, so collected achievements immediately leave "In Logic".
         */
        private function _refreshAchievementPanel():void {
            if (_achievementLogicEvaluator != null) _achievementLogicEvaluator.markDirty();
            if (_achPanelPatcher != null && _achievementLogicEvaluator != null) {
                _achPanelPatcher.updateLogicFlags(_achievementLogicEvaluator.getInLogicAchApIds());
                _achPanelPatcher.updateDots(_achievementLogicEvaluator.getRequirementsMetApIds());
                _achPanelPatcher.refreshIfActive();
            }
        }

        /**
         * Wired as `_achievementUnlocker.onAchievementSkipped`. Records the
         * gameId so _injectApDropIcons can render a vanilla achievement icon
         * for it at level end. Vanilla SP for these unlocks is not suppressed,
         * so the icon stands in for the SP the player just received.
         */
        private function _onExcludedAchievementUnlocked(gameId:int, skipReason:String):void {
            if (gameId < 0) return;
            _sessionExcludedAchievementGameIds.push(gameId);
            // Excluded achievements still earn (vanilla SP) when you beat a level —
            // count them in the Stats tab's per-level "Achis" column too.
            _creditBattleAchievement();
        }

        /**
         * Achievement-checked hook: credit it to the current battle's stage for
         * the Stats tab, then run the panel refresh.
         */
        private function _onAchievementChecked():void {
            _creditBattleAchievement();
            _refreshAchievementPanel();
        }

        /**
         * Inject AP-relevant drop icons onto the ending screen, ordered by
         * importance so the most progression-critical items appear leftmost
         * in the icon row (and animate in first):
         *
         *   1.  Field tokens
         *   1b. Map tiles  (direct items only; coarse field tokens use 4d)
         *   2.  Skill tomes
         *   3.  Battle trait scrolls
         *   4.  XP tomes
         *   4b. Gempouches  (per-tile / master / progressives)
         *   4c. Stash keys  (per-stage + per-tile / master pouches)
         *   4d. Tile pouches  (coarse per-tile field tokens)
         *   4e. Progressive variants (per-stage stage-specific icons,
         *       per-tile pouch icons)
         *   5.  Shadow cores  (one combined icon: AP-granted + monster drops)
         *   5b. Skillpoint bundles  (cyan-glow icon, summed per run)
         *   6.  Talisman fragments  (monster drops + AP-granted)
         *   7.  Endurance wave stones  (vanilla loot, endurance only)
         *   8.  Achievements
         *   9.  Remote items  (anything sent to another player — AP icon)
         *
         * Implementation: each priority gets its own pass over _sessionDrops
         * (or its dedicated source like _sessionGrantedFragments). A bit
         * redundant compared to one dispatch loop, but trivial to reorder
         * and easy to read.
         */
        private function _injectApDropIcons():void {
            if (_progressionBlocker == null || _connectionManager == null) return;
            var scMap:Object    = _connectionManager.shadowCoreMap;
            var tokenMap:Object = _connectionManager.tokenMap;
            if (scMap == null) return;

            var i:int;
            var entry:Object;
            var apId:int;

            // 1. Field tokens (self-bound only)
            for (i = 0; i < _sessionDrops.length; i++) {
                entry = _sessionDrops[i];
                if (entry.isForMe !== true) continue;
                apId = int(entry.apId);
                if (apId < 1 || apId > 122) continue;
                var rawStrId:* = (tokenMap != null) ? tokenMap[String(apId)] : null;
                if (rawStrId == null) continue;
                var stageId:int = GV.getFieldId(String(rawStrId));
                if (stageId >= 0) {
                    _progressionBlocker.addFieldTokenDropIcon(stageId);
                }
            }

            // 1b. Map tiles (direct items only — apIdToGameId resolves the gameId).
            // Coarse field tokens (1562-1600) get their own TilePouchDropIcon below.
            // Deduped: receiving the same tile twice in a run produces one icon.
            var seenTileGameIds:Object = {};
            for (i = 0; i < _sessionDrops.length; i++) {
                entry = _sessionDrops[i];
                if (entry.isForMe !== true) continue;
                apId = int(entry.apId);
                if (apId < 600 || apId > 625) continue;
                if (AV.serverData == null || AV.serverData.apIdToGameId == null) continue;
                var directGid:int = int(AV.serverData.apIdToGameId[apId]);
                _emitMapTileIconOnce(directGid, seenTileGameIds);
            }

            // 2. Skill tomes
            for (i = 0; i < _sessionDrops.length; i++) {
                entry = _sessionDrops[i];
                if (entry.isForMe !== true) continue;
                apId = int(entry.apId);
                if (apId < 700 || apId > 723) continue;
                _progressionBlocker.addSkillTomeDropIcon(apId - 700);
            }

            // 3. Battle trait scrolls
            for (i = 0; i < _sessionDrops.length; i++) {
                entry = _sessionDrops[i];
                if (entry.isForMe !== true) continue;
                apId = int(entry.apId);
                if (apId < 800 || apId > 814) continue;
                _progressionBlocker.addBattleTraitScrollDropIcon(apId - 800);
            }

            // 4. XP tomes (Tattered / Worn / Ancient) — pass the actual level
            // count from LevelUnlocker so the tooltip can show "Grants N levels".
            for (i = 0; i < _sessionDrops.length; i++) {
                entry = _sessionDrops[i];
                if (entry.isForMe !== true) continue;
                apId = int(entry.apId);
                if (apId < 1100 || apId > 1199) continue;
                _progressionBlocker.addXpTomeDropIcon(apId, _levelUnlocker.levelsForApId(apId));
            }

            // 4b. Gempouches:
            //   626-651  per-tile distinct
            //   652      per-tile progressive
            //   1614     master
            // Per-tile-progressive (652) is a single fungible item id added 26
            // times to the pool, so two copies received in the same session
            // would otherwise both stamp the same getItemCount() reading on
            // their tooltip. Pre-count this session's progressive drops and
            // hand each icon its own ordinal so the Nth icon shows tile N.
            var pouchProgNext:int = _firstProgressiveOrdinal(652);
            for (i = 0; i < _sessionDrops.length; i++) {
                entry = _sessionDrops[i];
                if (entry.isForMe !== true) continue;
                apId = int(entry.apId);
                var isPouchDistinct:Boolean = (apId >= 626 && apId <= 652);
                var isPouchMaster:Boolean   = (apId == 1614);
                if (!isPouchDistinct && !isPouchMaster) continue;
                var pouchOrd:int = (apId == 652) ? pouchProgNext++ : 0;
                _progressionBlocker.addGempouchDropIcon(apId, pouchOrd);
            }

            // 4c. Wizard Stash keys:
            //   1400-1521  per-stage (one per stage)
            //   1522-1547  per-tile pouch
            //   1561       master pouch
            // Per-stage progressive (1619) handled below from
            // _sessionStashStageProgressiveUnlocks. Per-tile progressive
            // (1620) handled in 4e.
            for (i = 0; i < _sessionDrops.length; i++) {
                entry = _sessionDrops[i];
                if (entry.isForMe !== true) continue;
                apId = int(entry.apId);
                if (apId >= 1400 && apId <= 1521) {
                    _progressionBlocker.addWizStashKeyDropIcon(apId);
                } else if ((apId >= 1522 && apId <= 1547) || apId == 1561) {
                    _progressionBlocker.addKeyPouchDropIcon(apId);
                }
            }

            // 4d. Coarse field-token pouches:
            //   1562-1587  per-tile
            // One TilePouchDropIcon per copy received. Per-stage progressive
            // (1616) handled below from _sessionFieldStageProgressiveUnlocks.
            // Per-tile progressive (1617) handled in 4e.
            for (i = 0; i < _sessionDrops.length; i++) {
                entry = _sessionDrops[i];
                if (entry.isForMe !== true) continue;
                apId = int(entry.apId);
                if (apId < 1562 || apId > 1587) continue;
                _progressionBlocker.addTilePouchDropIcon(apId);
            }

            // 4e. Progressive variants (1616-1620). Per-stage variants resolve
            // to the specific stage and reuse FieldTokenDropIcon /
            // WizStashKeyDropIcon. Per-tile variants get one generic pouch
            // icon per copy received.
            var stageLocIdMap:Object = ConnectionManager.stageLocIds;
            // Same multi-copy ordinal handling as 4b: 1617 (per-tile field
            // token progressive) and 1620 (per-tile stash key progressive)
            // are fungible and rely on per-icon ordinals to render the right
            // tile in the tooltip.
            var fieldTileProgNext:int = _firstProgressiveOrdinal(1617);
            var stashTileProgNext:int = _firstProgressiveOrdinal(1620);
            for (i = 0; i < _sessionDrops.length; i++) {
                entry = _sessionDrops[i];
                if (entry.isForMe !== true) continue;
                apId = int(entry.apId);
                if (apId == 1617) {
                    _progressionBlocker.addTilePouchDropIcon(apId, fieldTileProgNext++);
                } else if (apId == 1620) {
                    _progressionBlocker.addKeyPouchDropIcon(apId, stashTileProgNext++);
                }
            }
            for (var fpi:int = 0; fpi < _sessionFieldStageProgressiveUnlocks.length; fpi++) {
                var fpStrId:String = String(_sessionFieldStageProgressiveUnlocks[fpi]);
                var fpStageId:int = GV.getFieldId(fpStrId);
                if (fpStageId >= 0) {
                    _progressionBlocker.addFieldTokenDropIcon(fpStageId);
                }
            }
            for (var spi:int = 0; spi < _sessionStashStageProgressiveUnlocks.length; spi++) {
                var spStrId:String = String(_sessionStashStageProgressiveUnlocks[spi]);
                if (stageLocIdMap == null) continue;
                var spLocId:int = int(stageLocIdMap[spStrId]);
                if (spLocId <= 0) continue;
                _progressionBlocker.addWizStashKeyDropIcon(1400 + spLocId - 1);
            }

            // 5. Shadow cores: one combined icon (AP cores routed to us + monster drops).
            // Cores routed to other players are not summed here — they get their own
            // AP icon in the remote-items pass below.
            var apShadowCores:int = 0;
            for (i = 0; i < _sessionDrops.length; i++) {
                entry = _sessionDrops[i];
                if (entry.isForMe !== true) continue;
                var key:String = String(entry.apId);
                if (key in scMap) apShadowCores += int(scMap[key]);
            }
            var monsterShadowCores:int = 0;
            if (GV.ingameCore != null && GV.ingameCore.ocLootShadowCoreNum != null) {
                monsterShadowCores = int(GV.ingameCore.ocLootShadowCoreNum.g());
            }
            var totalShadowCores:int = apShadowCores + monsterShadowCores;
            if (totalShadowCores > 0) {
                _progressionBlocker.addShadowCoreDropIcon(totalShadowCores);
            }

            // 5b. SP items (apId 1700-1703: 3 fixed bundle tiers + the single
            // Skillpoint): sum across all received this run into one cyan-glow
            // icon. Per-tier SP value is fixed (slot_data spBundleValues).
            var totalSkillPoints:int = 0;
            for (i = 0; i < _sessionDrops.length; i++) {
                entry = _sessionDrops[i];
                if (entry.isForMe !== true) continue;
                apId = int(entry.apId);
                if (apId < 1700 || apId > 1703) continue;
                totalSkillPoints += AV.serverData.serverOptions.getSpBundleValue(apId);
            }
            if (totalSkillPoints > 0) {
                _progressionBlocker.addSkillPointDropIcon(totalSkillPoints);
            }

            // 6. Talisman fragments: one icon per fragment we ended up with.
            // Monster drops + AP-granted fragments are different OBJECTS so iterating
            // both sources without dedup never produces a duplicate icon.
            if (GV.ppd != null && GV.ppd.talismanInventory != null) {
                var inv:Array = GV.ppd.talismanInventory;

                if (GV.ingameCore != null && GV.ingameCore.ocLootTalFrags != null) {
                    var ocLoot:Array = GV.ingameCore.ocLootTalFrags;
                    for (i = 0; i < ocLoot.length; i++) {
                        var monsterFrag:* = ocLoot[i];
                        if (monsterFrag != null && inv.indexOf(monsterFrag) != -1) {
                            _progressionBlocker.addTalismanFragmentDropIcon(monsterFrag);
                        }
                    }
                }

                for (i = 0; i < _sessionGrantedFragments.length; i++) {
                    var apFrag:* = _sessionGrantedFragments[i];
                    if (apFrag != null && inv.indexOf(apFrag) != -1) {
                        _progressionBlocker.addTalismanFragmentDropIcon(apFrag);
                    }
                }
            }

            // 7. Endurance wave stones (vanilla loot, captured by tickDropIcons)
            var ews:int = _progressionBlocker.pendingEnduranceWaveStones;
            if (ews > 0) {
                _progressionBlocker.addEnduranceWaveStoneDropIcon(ews);
            }

            // 8. Achievements
            for (i = 0; i < _sessionDrops.length; i++) {
                entry = _sessionDrops[i];
                if (entry.isForMe !== true) continue;
                apId = int(entry.apId);
                if (apId < 2000 || apId > 2636) continue;
                var achGameId:int = _achievementUnlocker.findGameIdByApId(apId);
                if (achGameId >= 0) {
                    _progressionBlocker.addAchievementDropIcon(achGameId);
                }
            }

            // 8b. Excluded achievements — earned in-game but with no AP
            // location. Render a vanilla achievement icon so the unlock is
            // still visible; the player has already received vanilla SP for
            // these (we don't suppress it).
            for (i = 0; i < _sessionExcludedAchievementGameIds.length; i++) {
                _progressionBlocker.addAchievementDropIcon(
                    int(_sessionExcludedAchievementGameIds[i]));
            }

            // 9. Remote items: anything routed to another player gets a generic AP
            // icon, regardless of whether the apId is in our game or not.
            for (i = 0; i < _sessionDrops.length; i++) {
                entry = _sessionDrops[i];
                if (entry.isForMe === true) continue;
                _progressionBlocker.addRemoteItemDropIcon(
                    String(entry.name),
                    String(entry.recipient),
                    int(entry.flags));
            }

            // Kick off the vanilla one-by-one reveal animation. No-op if stats
            // rolling is still in progress (the natural transition will pick it
            // up once stats finish, since dropIcons.length > 0 by then).
            _progressionBlocker.playDropIconsAnimation();
        }

        private function onSettingsClicked():void {
            if (_slotSettings == null) return;
            if (_slotSettings.isOpen) {
                _slotSettings.close();
            } else {
                _slotSettings.open();
            }
        }

        private function onConnectionError(msg:String):void {
            // Auto-connect failed — show the overlay so the player can correct settings.
            ensureConnectionOverlay();
            _connectionManager.failConnection();
            if (_connectionPanel != null) _connectionPanel.showError(msg);
        }

        private function onConnectionPanelReset():void {
            if (_connectionPanel != null) _connectionPanel.resetState();
            if (_disconnectPanel != null) _disconnectPanel.resetState();
        }

        private function onApUnexpectedlyDisconnected():void {
            if (_modButtons != null) _modButtons.settingsVisible = false;
            if (_slotSettings != null) _slotSettings.close();
            if (_disconnectPanel == null || !_disconnectPanelOnStage) return;
            _disconnectPanel.resetState();
            _disconnectPanel.visible = true;
            // Keep it above other children so it's always readable
            if (this.stage != null) {
                this.stage.setChildIndex(_disconnectPanel, this.stage.numChildren - 1);
            }
            _logger.log(MOD_NAME, "Disconnect panel shown");
        }

        private function hideDisconnectPanel():void {
            if (_disconnectPanel != null) {
                _disconnectPanel.visible = false;
                _disconnectPanel.resetState();
            }
        }

        private function onDisconnectPanelReconnect():void {
            _disconnectPanel.setReconnecting(true);
            startConnectionForSlot();
        }

        // -----------------------------------------------------------------------
        // Offline items collector — persistence + diff sync helpers

        /** Push the persisted seen-set from SaveManager into the collector. */
        private function _loadSeenOfflineApIdsIntoCollector():void {
            if (_offlineItemsCollector == null || _saveManager == null) return;
            var ids:Array = _saveManager.seenOfflineApIds;
            var set:Object = {};
            if (ids != null) {
                for each (var id:* in ids) set[String(int(id))] = true;
            }
            _offlineItemsCollector.seenApIds = set;
        }

        /** Persist the collector's seen-set via SaveManager. */
        private function _persistSeenOfflineApIds():void {
            if (_offlineItemsCollector == null || _saveManager == null) return;
            _saveManager.seenOfflineApIds = _offlineItemsCollector.seenApIdsAsArray;
            _saveManager.saveSlotData();
        }

        /**
         * Resolver invoked by OfflineItemsCollector for each newly-seen apId.
         * Returns { name, sender, iconBmpd? } for the grid cell. iconBmpd is
         * pre-built here only for ranges that need mod-side context the
         * panel's own icon factory doesn't have access to (e.g. achievement
         * gameId lookup, which lives on AchievementUnlocker). For everything
         * else, McOfflineItems builds the icon itself from the apId.
         */
        private function _resolveOfflineItemEntry(apId:int, item:Object):Object {
            var name:String = itemName(apId);
            if (name == null) name = "Item #" + apId;

            var sender:String = null;
            if (item != null && item.player != null) {
                var senderSlot:int = int(item.player);
                if (senderSlot > 0 && AV.archipelagoData != null && AV.archipelagoData.players != null) {
                    var pd:Object = AV.archipelagoData.players[senderSlot];
                    if (pd != null && pd.name != null) sender = String(pd.name);
                }
            }

            var iconBmpd:* = null;
            try {
                // Achievement icons: McDropIconOutcome(ACHIEVEMENT, gameId)
                // needs the game-internal achievement id, which only
                // AchievementUnlocker knows (apId → gameId via game_data.json).
                if (apId >= 2000 && apId <= 2636 && _achievementUnlocker != null
                        && GV.achiCollection != null && GV.achiCollection.achisById != null) {
                    var gid:int = _achievementUnlocker.findGameIdByApId(apId);
                    if (gid >= 0 && GV.achiCollection.achisById[gid] != null) {
                        iconBmpd = (new McDropIconOutcome(DropType.ACHIEVEMENT, gid)).bmpdIcon;
                    }
                }
            } catch (errIcon:Error) {
                _logger.log(MOD_NAME, "_resolveOfflineItemEntry icon error apId="
                    + apId + ": " + errIcon.message);
            }

            return {
                name: name,
                sender: sender,
                iconBmpd: iconBmpd,
                sortPriority: _offlineSortPriority(apId)
            };
        }

        /**
         * Sort priority for the offline-items grid. Lower = earlier in the grid.
         * Categories cluster together so the player sees thematic groups: tile-
         * related items first, then quality-of-life unlocks, then collectables,
         * then filler. Within a priority bucket, OfflineItemsCollector keeps
         * insertion order (which is server-item-array order ≈ chronological).
         */
        private function _offlineSortPriority(apId:int):int {
            // Field tokens — all granularities, including progressive singletons.
            if (apId >= 1 && apId <= 122)         return 1;
            if (apId >= 1562 && apId <= 1600)     return 1;
            var so:* = AV.serverData != null ? AV.serverData.serverOptions : null;
            if (so != null) {
                if (so.fieldTokenPerStageProgressiveId > 0
                        && apId == so.fieldTokenPerStageProgressiveId) return 1;
                if (so.fieldTokenPerTileProgressiveId > 0
                        && apId == so.fieldTokenPerTileProgressiveId)  return 1;
            }
            // Map tiles
            if (apId >= 600 && apId <= 625) return 2;
            // Gempouches — distinct + master + progressive
            if (apId >= 626 && apId <= 652)       return 3;
            if (apId == 1614)                     return 3;
            // Wizard Stash keys — all granularities
            if (apId >= 1400 && apId <= 1561)     return 4;
            if (so != null) {
                if (so.stashKeyPerStageProgressiveId > 0
                        && apId == so.stashKeyPerStageProgressiveId) return 4;
                if (so.stashKeyPerTileProgressiveId > 0
                        && apId == so.stashKeyPerTileProgressiveId)  return 4;
            }
            // Skills
            if (apId >= 700 && apId <= 723) return 5;
            // Battle traits
            if (apId >= 800 && apId <= 814) return 6;
            // Talismans
            if ((apId >= 900 && apId <= 952) || (apId >= 1200 && apId <= 1246)) return 7;
            // Shadow cores
            if ((apId >= 1000 && apId <= 1016) || (apId >= 1300 && apId <= 1351)) return 8;
            // XP tomes
            if (apId >= 1100 && apId <= 1199) return 9;
            // Skill points
            if (apId >= 1700 && apId <= 1703) return 10;
            // Achievements
            if (apId >= 2000 && apId <= 2636) return 11;
            // Other (other-game items, unmapped ranges)
            return 99;
        }

        /**
         * Tooltip renderer for the offline-items grid. Mirrors vanilla
         * IngameInfoPanelRenderer2.renderDropIconInfoPanel exactly for ranges
         * vanilla supports, and uses the existing custom tooltip text from
         * XpTomeDropIcon / GempouchDropIcon / SkillPointDropIcon for ranges
         * vanilla doesn't.
         *
         * Vanilla TALISMAN_FRAGMENT and ACHIEVEMENT delegate to selectorCore
         * panels (renderInfoPanelFragment, renderAchiInfoPanel) — those panels
         * do their own reset() and addChild(vIp), so when this returns true
         * the caller (McOfflineItems._onCellOver) skips the fallback.
         *
         * Returns true on success so the caller knows the title text is
         * populated; false makes McOfflineItems print a generic "<name>"
         * fallback instead.
         */
        private function _renderOfflineTooltip(vIp:*, apId:int):Boolean {
            try {
                // Field tokens (1-122)
                if (apId >= 1 && apId <= 122) {
                    var strId:* = AV.serverData != null ? AV.serverData.tokenMap[String(apId)] : null;
                    if (strId == null) return false;
                    vIp.reset(180);
                    vIp.addTextfield(0xFFFF81, "Token for field " + String(strId), false, 12);
                    vIp.addExtraHeight(-4);
                    return true;
                }
                // Map tiles (600-625)
                if (apId >= 600 && apId <= 625) {
                    if (GV.selectorCore == null || GV.selectorCore.mapTiles == null) return false;
                    if (AV.serverData == null || AV.serverData.apIdToGameId == null) return false;
                    var tileGid:int = int(AV.serverData.apIdToGameId[apId]);
                    var tile:* = GV.selectorCore.mapTiles[tileGid];
                    if (tile == null) return false;
                    vIp.reset(180);
                    vIp.addTextfield(0xFFFF81, "Map tile " + String(tile.strId), false, 12);
                    vIp.addExtraHeight(-4);
                    return true;
                }
                // Skill tomes (700-723)
                if (apId >= 700 && apId <= 723) {
                    if (GV.selectorCore == null || GV.selectorCore.pnlSkills == null) return false;
                    var skillTitle:String = String(GV.selectorCore.pnlSkills.skillTitles[apId - 700]);
                    vIp.reset(290);
                    vIp.addTextfield(0xFFCC00, skillTitle, true, 13);
                    vIp.addTextfield(0xFFFF81, "Skill Tome", false, 11);
                    vIp.addTextfield(0xD2C2A0, "Will be added to the skills panel", false, 11);
                    return true;
                }
                // Battle trait scrolls (800-814)
                if (apId >= 800 && apId <= 814) {
                    if (GV.selectorCore == null || GV.selectorCore.renderer == null) return false;
                    var traitTitle:String = String(GV.selectorCore.renderer.traitTitles[apId - 800]);
                    vIp.reset(360);
                    vIp.addTextfield(0xFFCC00, traitTitle, true, 13);
                    vIp.addTextfield(0xFFFF81, "Battle Trait Scroll", false, 11);
                    vIp.addTextfield(0xD2C2A0, "Will be added to the battle traits panel", false, 11);
                    vIp.addTextfield(0xBBBBBB, "You can add traits to the battle\nafter selecting a field on the map", false, 11);
                    return true;
                }
                // Talisman fragments (900-952, 1200-1246) — delegate to vanilla.
                if ((apId >= 900 && apId <= 952) || (apId >= 1200 && apId <= 1246)) {
                    if (AV.serverData == null || AV.serverData.talismanMap == null) return false;
                    var talData:* = AV.serverData.talismanMap[String(apId)];
                    if (talData == null) return false;
                    var parts:Array = String(talData).split("/");
                    if (parts.length < 4) return false;
                    if (GV.selectorCore == null || GV.selectorCore.pnlTalisman == null) return false;
                    var frag:TalismanFragment = new TalismanFragment(
                        int(parts[0]), int(parts[1]), int(parts[2]), int(parts[3]));
                    // The vanilla renderer reads pFrag.bmpInTalisman / bmpInInventory;
                    // those are populated lazily by talFragBitmapCreator. Without
                    // this call the renderer throws (or shows a blank fragment).
                    if (GV.talFragBitmapCreator != null && frag.bmpInInventory == null) {
                        GV.talFragBitmapCreator.giveTalFragBitmaps(frag);
                    }
                    GV.selectorCore.pnlTalisman.renderInfoPanelFragment(frag);
                    return true;
                }
                // Shadow cores (1000-1016, 1300-1351)
                if ((apId >= 1000 && apId <= 1016) || (apId >= 1300 && apId <= 1351)) {
                    var amount:int = 1;
                    if (AV.serverData != null && AV.serverData.shadowCoreMap != null) {
                        var amt:* = AV.serverData.shadowCoreMap[String(apId)];
                        if (amt != null) amount = int(amt);
                    }
                    if (amount < 1) amount = 1;
                    vIp.reset(360);
                    vIp.addTextfield(0xFFA42F, amount + (amount > 1 ? " shadow cores" : " shadow core"), false, 13);
                    vIp.addExtraHeight(5);
                    vIp.addSeparator(-2);
                    vIp.addTextfield(0xC1C1C1, "Shadow cores can be used to:", false, 11);
                    vIp.addTextfield(0xDEB349, " - Boost talisman fragment drop rarity", true, 11);
                    vIp.addTextfield(0xC0C1C1, " - Unlock talisman slots", true, 11);
                    vIp.addTextfield(0xDEB349, " - Upgrade talisman fragments", true, 11);
                    vIp.addTextfield(0xC0C1C1, " - Change talisman fragment shapes", true, 11);
                    vIp.addTextfield(0xDEB349, " - Get more skill points", false, 11);
                    vIp.addExtraHeight(-4);
                    return true;
                }
                // XP tomes (1100-1199) — same text XpTomeDropIcon shows on level-end.
                if (apId >= 1100 && apId <= 1199) {
                    var label:String = "Tattered Scroll";
                    if (apId >= 1132 && apId <= 1137) label = "Worn Tome";
                    else if (apId >= 1138 && apId <= 1139) label = "Ancient Grimoire";
                    var lv:int = (_levelUnlocker != null) ? _levelUnlocker.levelsForApId(apId) : 0;
                    vIp.reset(260);
                    vIp.addTextfield(0xFFD700, label, false, 13);
                    vIp.addTextfield(0xCCCCCC, "Wizard XP Tome", false, 11);
                    var grantText:String = (lv > 0)
                        ? ("Grants " + lv + " wizard level" + (lv == 1 ? "" : "s"))
                        : "Grants wizard levels when collected";
                    vIp.addTextfield(0x99FF99, grantText, false, 11);
                    return true;
                }
                // SP items (1700-1703: 3 fixed bundle tiers + single Skillpoint)
                // — value per tier is fixed and arrives via slot_data.
                if (apId >= 1700 && apId <= 1703) {
                    var skp:int = AV.serverData.serverOptions.getSpBundleValue(apId);
                    var spName:String = AV.serverData.serverOptions.getSpItemName(apId);
                    vIp.reset(280);
                    vIp.addTextfield(0xFFD700, spName, false, 13);
                    vIp.addTextfield(0xCCCCCC, "Skill Points", false, 11);
                    vIp.addTextfield(0x99FF99, "+" + skp + " skill point" + (skp == 1 ? "" : "s") + ".", false, 11);
                    return true;
                }
                // Achievements (2000-2636) — delegate to vanilla.
                if (apId >= 2000 && apId <= 2636) {
                    if (_achievementUnlocker == null || GV.selectorCore == null
                            || GV.selectorCore.pnlAchievements == null
                            || GV.achiCollection == null
                            || GV.achiCollection.achisById == null) return false;
                    var gid:int = _achievementUnlocker.findGameIdByApId(apId);
                    if (gid < 0 || GV.achiCollection.achisById[gid] == null) return false;
                    GV.selectorCore.pnlAchievements.renderAchiInfoPanel(GV.achiCollection.achisById[gid]);
                    return true;
                }
                // Stash keys (1400-1561) — name from itemName().
                if (apId >= 1400 && apId <= 1561) {
                    var keyName:String = itemName(apId);
                    if (keyName == null) return false;
                    vIp.reset(280);
                    vIp.addTextfield(0x99CCFF, keyName, false, 13);
                    vIp.addTextfield(0xCCCCCC, "Wizard Stash Key", false, 11);
                    return true;
                }
                // Per-tile field tokens (1562-1587).
                if (apId >= 1562 && apId <= 1587) {
                    var tokenName:String = itemName(apId);
                    if (tokenName == null) return false;
                    vIp.reset(280);
                    vIp.addTextfield(0xFFFF81, tokenName, false, 13);
                    vIp.addTextfield(0xCCCCCC, "Field Tokens (bundle)", false, 11);
                    return true;
                }
                // ---------- Progressive variants ----------
                // Each progressive singleton renders a count-aware tooltip:
                // title = item name, body = "Unlocks ... (N/total unlocked)".
                // The renderer reads getItemCount live so the count reflects
                // the player's current progress, not when the cell was built.
                var prgOpts:* = AV.serverData != null ? AV.serverData.serverOptions : null;
                if (prgOpts != null) {
                    // Progressive tooltips use the starter-first orders so the
                    // "Next: <prefix>" line reflects what the next received
                    // copy will actually unlock.
                    var stagOrder:Array = prgOpts.progressiveStageOrder as Array;
                    var tileOrder:Array = prgOpts.progressiveTileOrder as Array;

                    if (prgOpts.fieldTokenPerStageProgressiveId > 0
                            && apId == prgOpts.fieldTokenPerStageProgressiveId) {
                        return _renderProgressiveTooltip(vIp, apId,
                            "Progressive Field Token", "Field Token",
                            "Unlocks the next stage", stagOrder, true);
                    }
                    if (prgOpts.fieldTokenPerTileProgressiveId > 0
                            && apId == prgOpts.fieldTokenPerTileProgressiveId) {
                        return _renderProgressiveTooltip(vIp, apId,
                            "Progressive Field Token", "Field Token (per tile)",
                            "Unlocks all stages on the next tile", tileOrder, true);
                    }
                    if (prgOpts.stashKeyPerStageProgressiveId > 0
                            && apId == prgOpts.stashKeyPerStageProgressiveId) {
                        return _renderProgressiveTooltip(vIp, apId,
                            "Progressive Stash Key", "Wizard Stash Key (per stage)",
                            "Unlocks the next stash", stagOrder, true);
                    }
                    if (prgOpts.stashKeyPerTileProgressiveId > 0
                            && apId == prgOpts.stashKeyPerTileProgressiveId) {
                        return _renderProgressiveTooltip(vIp, apId,
                            "Progressive Stash Key", "Wizard Stash Key (per tile)",
                            "Unlocks all stashes on the next tile", tileOrder, true);
                    }
                }
                // Gempouches (626-652) — exact match to GempouchDropIcon._onMouseOver.
                if (apId >= 626 && apId <= 652) {
                    var opts:* = AV.serverData != null ? AV.serverData.serverOptions : null;
                    var order:Array = (opts != null) ? opts.gemPouchPlayOrder as Array : null;
                    var progressiveId:int = (opts != null) ? int(opts.gemPouchProgressiveId) : 652;
                    if (progressiveId <= 0) progressiveId = 652;

                    var gpTitle:String;
                    var gpBody:String;
                    if (apId == progressiveId) {
                        var copies:int = (AV.sessionData != null)
                            ? AV.sessionData.getItemCount(apId) : 0;
                        var total:int = (order != null) ? order.length : 26;
                        gpTitle = "Progressive Gempouch";
                        gpBody  = "Unlocks gems on the next world. ("
                            + copies + "/" + total + " worlds unlocked)";
                    } else {
                        var gpIdx:int = apId - 626;
                        var prefix:String = (order != null && gpIdx >= 0 && gpIdx < order.length)
                            ? String(order[gpIdx]) : "?";
                        gpTitle = "Gempouch (" + prefix + ")";
                        gpBody  = "Unlocks gems on stages of world " + prefix + ".";
                    }
                    vIp.reset(280);
                    vIp.addTextfield(0xFFD700, gpTitle, false, 13);
                    vIp.addTextfield(0xCCCCCC, "Gem Pouch", false, 11);
                    vIp.addTextfield(0x99FF99, gpBody, false, 11);
                    return true;
                }
            } catch (err:Error) {
                _logger.log(MOD_NAME, "_renderOfflineTooltip error apId=" + apId + ": " + err.message);
            }
            return false;
        }

        /**
         * Shared tooltip renderer for progressive singleton items. Mirrors the
         * format GempouchDropIcon uses — title (gold), subtitle (grey),
         * count-aware body (green) showing "(N/total unlocked)".
         *
         * @param order    If non-null, drives the body line "Next: <prefix>"
         *                 by reading order[N].
         * @param showNext If true and order is non-null, append the next-to-
         *                 unlock prefix/sid to the body.
         * @param fixedTotal Override for `total` when no order list applies.
         */
        private function _renderProgressiveTooltip(vIp:*, apId:int,
                title:String, subtitle:String, bodyLead:String,
                order:Array, showNext:Boolean, fixedTotal:int = 0):Boolean {
            try {
                var copies:int = (AV.sessionData != null) ? AV.sessionData.getItemCount(apId) : 0;
                var total:int  = (order != null) ? order.length : fixedTotal;
                if (total <= 0) total = (order != null) ? order.length : 1;

                var body:String = bodyLead + ". (" + copies + "/" + total + " unlocked)";
                if (showNext && order != null && copies < order.length) {
                    body += "\nNext: " + String(order[copies]);
                }

                vIp.reset(300);
                vIp.addTextfield(0xFFD700, title, false, 13);
                vIp.addTextfield(0xCCCCCC, subtitle, false, 11);
                vIp.addTextfield(0x99FF99, body, false, 11);
                return true;
            } catch (err:Error) {
                _logger.log(MOD_NAME, "_renderProgressiveTooltip error apId="
                    + apId + ": " + err.message);
                return false;
            }
        }

        // -----------------------------------------------------------------------
        // Item handling

        private function grantItem(apId:int):void {
            try {
                try {
                _logger.log(MOD_NAME, "grantItem called with apId=" + apId);

                // Mark this apId as seen so it doesn't reappear in the
                // next session's offline-items diff. Without this, items
                // received live during a play session would be treated as
                // unseen on next reconnect and re-pop in the panel.
                if (_offlineItemsCollector != null) _offlineItemsCollector.markSeen(apId);

                // Feed the in-game tracker. onItem MUST run before the dispatch
                // because progressive paths read getItemCount(apId) to decide
                // which entry of progressive*Order to grant — but evaluator
                // recompute + UI refresh have to wait until AFTER the dispatch
                // (see finally block below). Marking the evaluators dirty here
                // and triggering an eager logic read (e.g. via the achievement
                // panel) would cache a pre-dispatch `_inLogicByStrId` and clear
                // _dirty, leaving every subsequent stage check returning the
                // stale "before this item was applied" answer until the next
                // item arrives. The bug that manifested for per-tile progressive
                // field tokens (tile + pouch owned but stages stuck out of logic).
                AV.sessionData.onItem(apId);

                var strId:String = AV.serverData.tokenMap[String(apId)];
                if (strId != null) {
                    _logger.log(MOD_NAME, "  → Field token for stage: " + strId);
                    _stageUnlocker.unlockStage(strId);
                    _receivedToast.addItem("Received " + strId + " Field Token", ItemColors.forApId(apId));
                    return;
                }
                if (apId >= 700 && apId <= 723) {
                    _logger.log(MOD_NAME, "  → Skill apId: " + apId);
                    if (_progressionBlocker != null) _progressionBlocker.markSkillGranted(apId - 700);
                    _skillUnlocker.unlockSkill(apId);
                    return;
                }
                if (apId >= 800 && apId <= 814) {
                    _logger.log(MOD_NAME, "  → Battle trait apId: " + apId);
                    if (_progressionBlocker != null) _progressionBlocker.markTraitGranted(apId - 800);
                    _traitUnlocker.unlockBattleTrait(apId);
                    return;
                }
                if (apId >= 1100 && apId <= 1199) {
                    _logger.log(MOD_NAME, "  → XP tome apId: " + apId);
                    _levelUnlocker.grantXpFromApId(apId, itemName(apId));
                    return;
                }
                if (apId >= 600 && apId <= 625) {
                    _logger.log(MOD_NAME, "  → Map tile apId: " + apId);
                    var tileGameId:int = int(AV.serverData.apIdToGameId[apId]);
                    if (GV.ppd != null && tileGameId >= 0 && tileGameId < GV.ppd.gainedMapTiles.length) {
                        GV.ppd.gainedMapTiles[tileGameId] = true;
                        _mapTilesUnlocked = false;
                        _logger.log(MOD_NAME, "  Map tile gameId=" + tileGameId + " unlocked");
                    }
                    return;
                }
                if ((apId >= 900 && apId <= 952) || (apId >= 1200 && apId <= 1246)) {
                    _logger.log(MOD_NAME, "  → Talisman fragment apId: " + apId);
                    var grantedFrag:* = _talismanUnlocker.grantFragment(apId);
                    if (grantedFrag != null) _sessionGrantedFragments.push(grantedFrag);
                    return;
                }
                if ((apId >= 1000 && apId <= 1016) || (apId >= 1300 && apId <= 1351)) {
                    _logger.log(MOD_NAME, "  → Shadow core apId: " + apId);
                    _shadowCoreUnlocker.grantShadowCores(apId);
                    var scLabel:String = (AV.serverData != null
                            && AV.serverData.shadowCoreNameMap != null
                            && AV.serverData.shadowCoreNameMap[String(apId)] != null)
                        ? String(AV.serverData.shadowCoreNameMap[String(apId)])
                        : "Shadow Cores";
                    _receivedToast.addItem("Received " + scLabel, ItemColors.forApId(apId));
                    return;
                }
                if (apId >= 1400 && apId <= 1521) {
                    // Per-stage Wizard Stash key — gates the per-level stash AP check.
                    var stashLocId:int = apId - 1400 + 1;
                    var stashStrId:String = null;
                    var stageLocIdMap:Object = ConnectionManager.stageLocIds;
                    for (var sid:String in stageLocIdMap) {
                        if (int(stageLocIdMap[sid]) == stashLocId) {
                            stashStrId = sid;
                            break;
                        }
                    }
                    if (stashStrId != null) {
                        AV.sessionData.markStashUnlocked(stashStrId);
                        _receivedToast.addItem("Received Wizard Stash " + stashStrId + " Key", ItemColors.forApId(apId));
                        _logger.log(MOD_NAME, "  → Wizard stash key for " + stashStrId);
                    } else {
                        _logger.log(MOD_NAME, "  grantItem: stash key apId=" + apId + " — no matching stage");
                    }
                    return;
                }
                if (apId >= 1522 && apId <= 1547) {
                    // Per-tile stash key (one per stage prefix). Unlocks every
                    // stash whose stage starts with the matching prefix.
                    _grantStashKeyByPrefix(apId);
                    return;
                }
                if (apId == 1561) {
                    // Master stash key. Unlocks every stash.
                    _grantMasterStashKey();
                    return;
                }
                if (apId >= 1562 && apId <= 1587) {
                    // Per-tile field token. Unlocks every stage whose str_id
                    // starts with the matching prefix.
                    _grantFieldTokenByPrefix(apId);
                    return;
                }
                // ---------- Progressive variants (singleton apIds, count-based) ----------
                // Each is a single item id added to the pool N times. The Nth
                // received copy unlocks the Nth entry in the relevant order.
                // The corresponding *ProgressiveId fields come from slot_data
                // (set in net.ApReceiver.handleConnected). 0 means the slot
                // never used this granularity, so we fall through.
                var so:* = (AV.serverData != null) ? AV.serverData.serverOptions : null;
                if (so != null) {
                    if (so.fieldTokenPerStageProgressiveId > 0
                            && apId == so.fieldTokenPerStageProgressiveId) {
                        _grantFieldTokenProgressivePerStage(apId);
                        return;
                    }
                    if (so.fieldTokenPerTileProgressiveId > 0
                            && apId == so.fieldTokenPerTileProgressiveId) {
                        _grantFieldTokenProgressivePerTile(apId);
                        return;
                    }
                    if (so.stashKeyPerStageProgressiveId > 0
                            && apId == so.stashKeyPerStageProgressiveId) {
                        _grantStashKeyProgressivePerStage(apId);
                        return;
                    }
                    if (so.stashKeyPerTileProgressiveId > 0
                            && apId == so.stashKeyPerTileProgressiveId) {
                        _grantStashKeyProgressivePerTile(apId);
                        return;
                    }
                    if (so.gemPouchProgressiveId > 0 && apId == so.gemPouchProgressiveId) {
                        // Gempouches don't change in-game state — gating is
                        // handled by SessionData.getItemCount on the mod side
                        // and is read live by HollowGemInjector etc. Just toast.
                        _receivedToast.addItem("Received Progressive Gempouch", ItemColors.forApId(apId));
                        _logger.log(MOD_NAME, "  → Progressive Gempouch (count="
                            + AV.sessionData.getItemCount(apId) + ")");
                        return;
                    }
                }
                if (apId >= 1700 && apId <= 1703) {
                    // SP items: 3 fixed bundle tiers (Small/Medium/Big) + the
                    // single Skillpoint. Fixed SP value arrives via slot_data.
                    var spAmount:int = AV.serverData.serverOptions.getSpBundleValue(apId);
                    var spName:String = AV.serverData.serverOptions.getSpItemName(apId);
                    _achievementUnlocker.awardSkillPoints(spAmount);
                    _receivedToast.addItem("Received " + spName + " (+" + spAmount + ")", ItemColors.forApId(apId));
                    _logger.log(MOD_NAME, "  → " + spName + ": +" + spAmount + " SP");
                    return;
                }
                if (apId >= 2000 && apId <= 2636) {
                    // Achievement IDs are now location-only (no items live in this range).
                    // If one ever arrives, it's a stale seed — log and ignore.
                    _logger.log(MOD_NAME, "  grantItem: stale achievement-as-item apId=" + apId
                        + " (achievement items removed; ignoring)");
                    return;
                }
                _logger.log(MOD_NAME, "  grantItem: no handler for AP ID " + apId);
                } finally {
                    // Post-dispatch invalidation: the dispatch mutates
                    // SessionData (tokensByStrId, itemCounts, stash unlocks,
                    // skills, traits...), so we mark the logic evaluators
                    // dirty AFTER it runs — never before. A pre-dispatch
                    // markDirty + eager logic read (the old shape of this
                    // block) would cache pre-dispatch state and clear _dirty,
                    // leaving every later read returning stale answers.
                    //
                    // We deliberately do NOT eagerly refresh any UI here.
                    // The two screens that display logic state — the selector
                    // (StageTinter via onSelectorFrame at ArchipelagoMod.as:1058)
                    // and the achievement panel (AchievementPanelPatcher's
                    // onSelectorFrame / onIngameFrame) — both poll the
                    // evaluators every frame they're visible and short-circuit
                    // via _dirty when nothing changed. So: if the player is on
                    // one of those screens, the next frame picks up the new
                    // state. If they're elsewhere (battle, main menu), no UI
                    // work fires until they next open one of those screens.
                    // markDotsDirty() bypasses the patcher's 30-frame throttle
                    // so a mid-screen item appears within one frame instead of
                    // half a second later.
                    if (_fieldLogicEvaluator != null) _fieldLogicEvaluator.markDirty();
                    if (_achievementLogicEvaluator != null) _achievementLogicEvaluator.markDirty();
                    if (_achPanelPatcher != null) _achPanelPatcher.markDotsDirty();

                    // Runs even when one of the dispatch branches returned —
                    // every item-grant path can transitively unlock L5, so we
                    // re-check the trigger after each receipt.
                    _maybeSendL5SkillHints();
                }
            } catch (err:Error) {
                _logger.log(MOD_NAME, "ERROR in grantItem(" + apId + "): " + err.message);
                _logger.log(MOD_NAME, "  Stack: " + err.getStackTrace());
            }
        }

        /**
         * Reconcile every stage's lock state against the current AP
         * collection (free stages + collected field tokens).  Vanilla PPD
         * construction always pre-unlocks W1 (PlayerProgressData.as:155),
         * so without this we'd leave W1 unlocked even when the player
         * chose a different starting stage.  Called from syncWithAP and
         * from the ppd-change handler — both points where the game might
         * have just pre-unlocked W1 on us.
         *
         * Logic per stage:
         *   - in freeStages OR token collected → unlock (xp=0) if locked
         *   - otherwise                        → lock (xp=-1) if currently
         *                                         unlocked-but-not-completed
         *   - already completed (xp>0)        → leave alone
         */
        // -----------------------------------------------------------------------
        // Coarse-granularity item handlers
        //
        // ID layout (mirrors apworld gating.py):
        //   1522-1547 stash tile keys (one per prefix in gemPouchPlayOrder)
        //   1561      stash master key
        //   1562-1587 field tile tokens (one per prefix)
        // For tile-keyed items, prefix = playOrder[apId - base]. Master keys
        // cover everything.

        // Map a tile prefix letter ("A".."Z") to the integer tile gameId
        // (0..25) used by GV.selectorCore.mapTiles. Tile letters wrap in
        // reverse order per WorldMapBuilder: gameId 0 = "Z", gameId 25 = "A",
        // so gameId = 25 - (letter - 'A').
        private static function _tileGameIdForPrefix(prefix:String):int {
            if (prefix == null || prefix.length == 0) return -1;
            var c:int = prefix.charCodeAt(0);
            if (c < 65 || c > 90) return -1; // not A-Z
            return 25 - (c - 65);
        }

        // Push a MapTileDropIcon for the given gameId, skipping duplicates
        // already added for this drain pass. seen is a transient {gid:true}
        // map maintained by the caller.
        private function _emitMapTileIconOnce(tileGameId:int, seen:Object):void {
            if (tileGameId < 0 || tileGameId >= 26) return;
            var key:String = String(tileGameId);
            if (seen[key] === true) return;
            seen[key] = true;
            _progressionBlocker.addMapTileDropIcon(tileGameId);
        }

        // For a fungible per-tile-progressive apId (652 / 1617 / 1620): figure
        // out the 1-based ordinal of the FIRST drop in the current session.
        // sessionData.getItemCount() reflects the post-receive total; pre-count
        // the session's drops for this apId and subtract to find what number
        // the first one in this batch was.
        private function _firstProgressiveOrdinal(apId:int):int {
            var sessionCount:int = 0;
            for (var i:int = 0; i < _sessionDrops.length; i++) {
                var e:Object = _sessionDrops[i];
                if (e.isForMe === true && int(e.apId) == apId) sessionCount++;
            }
            if (sessionCount == 0) return 1;
            var live:int = (AV.sessionData != null) ? AV.sessionData.getItemCount(apId) : sessionCount;
            return live - sessionCount + 1;
        }

        private function _prefixForTileApId(apId:int, base:int):String {
            var order:Array = AV.serverData != null && AV.serverData.serverOptions != null
                ? AV.serverData.serverOptions.gemPouchPlayOrder as Array
                : null;
            if (order == null || order.length == 0) return null;
            var idx:int = apId - base;
            if (idx < 0 || idx >= order.length) return null;
            return String(order[idx]);
        }

        private function _grantStashKeyByPrefix(apId:int):void {
            var prefix:String = _prefixForTileApId(apId, 1522);
            if (prefix == null) {
                _logger.log(MOD_NAME, "  grantItem: tile stash key apId=" + apId + " — no prefix mapping");
                return;
            }
            var count:int = 0;
            var byStrId:Object = AV.serverData.stagesByStrId;
            for (var sid:String in byStrId) {
                if (sid.charAt(0) == prefix) {
                    AV.sessionData.markStashUnlocked(sid);
                    count++;
                }
            }
            _receivedToast.addItem("Received Wizard Stash Tile " + prefix + " Key (" + count + " stashes)", ItemColors.forApId(apId));
            _logger.log(MOD_NAME, "  → Tile stash key " + prefix + " unlocked " + count + " stashes");
        }

        private function _grantMasterStashKey():void {
            var byStrId:Object = AV.serverData.stagesByStrId;
            var count:int = 0;
            for (var sid:String in byStrId) {
                AV.sessionData.markStashUnlocked(sid);
                count++;
            }
            _receivedToast.addItem("Received Wizard Stash Master Key (" + count + " stashes)", ItemColors.forApId(1561));
            _logger.log(MOD_NAME, "  → Master stash key unlocked " + count + " stashes");
        }

        private function _grantFieldTokenByPrefix(apId:int):void {
            var prefix:String = _prefixForTileApId(apId, 1562);
            if (prefix == null) {
                _logger.log(MOD_NAME, "  grantItem: tile field token apId=" + apId + " — no prefix mapping");
                return;
            }
            var count:int = 0;
            var byStrId:Object = AV.serverData.stagesByStrId;
            for (var sid:String in byStrId) {
                if (sid.charAt(0) == prefix) {
                    _stageUnlocker.unlockStage(sid);
                    AV.sessionData.markFieldTokenHeld(sid);
                    count++;
                }
            }
            _receivedToast.addItem("Received " + prefix + " Tile Field Token (" + count + " stages)", ItemColors.forApId(apId));
            _logger.log(MOD_NAME, "  → Tile field token " + prefix + " unlocked " + count + " stages");
        }

        // ---------- Progressive grant helpers ----------
        // Each handler reads the live count of the singleton apId via
        // AV.sessionData.getItemCount, finds the (count-1)-th entry in the
        // appropriate order (stage / tile / tier), and unlocks just that one
        // group. Earlier copies were already processed on previous calls.

        private function _grantFieldTokenProgressivePerStage(apId:int):void {
            var order:Array = AV.serverData != null && AV.serverData.serverOptions != null
                ? AV.serverData.serverOptions.progressiveStageOrder as Array : null;
            if (order == null || order.length == 0) {
                _logger.log(MOD_NAME, "  grantItem: per-stage progressive field token — no order");
                return;
            }
            var n:int = AV.sessionData.getItemCount(apId);
            if (n <= 0 || n > order.length) {
                _logger.log(MOD_NAME, "  grantItem: per-stage progressive field token count " + n + " out of range");
                return;
            }
            var sid:String = String(order[n - 1]);
            _stageUnlocker.unlockStage(sid);
            AV.sessionData.markFieldTokenHeld(sid);
            _sessionFieldStageProgressiveUnlocks.push(sid);
            _receivedToast.addItem("Received Progressive Field Token — unlocks " + sid, ItemColors.forApId(apId));
            _logger.log(MOD_NAME, "  → Progressive field token (per-stage) #" + n + " unlocks " + sid);
        }

        private function _grantFieldTokenProgressivePerTile(apId:int):void {
            var order:Array = AV.serverData != null && AV.serverData.serverOptions != null
                ? AV.serverData.serverOptions.progressiveTileOrder as Array : null;
            if (order == null || order.length == 0) {
                _logger.log(MOD_NAME, "  grantItem: per-tile progressive field token — no order");
                return;
            }
            var n:int = AV.sessionData.getItemCount(apId);
            if (n <= 0 || n > order.length) {
                _logger.log(MOD_NAME, "  grantItem: per-tile progressive field token count " + n + " out of range");
                return;
            }
            var prefix:String = String(order[n - 1]);
            var count:int = 0;
            var byStrId:Object = AV.serverData.stagesByStrId;
            for (var sid:String in byStrId) {
                if (sid.charAt(0) == prefix) {
                    _stageUnlocker.unlockStage(sid);
                    AV.sessionData.markFieldTokenHeld(sid);
                    count++;
                }
            }
            _receivedToast.addItem("Received Progressive Field Token — tile " + prefix
                + " (" + count + " stages)", ItemColors.forApId(apId));
            _logger.log(MOD_NAME, "  → Progressive field token (per-tile) #" + n
                + " unlocks tile " + prefix + " (" + count + " stages)");
        }

        private function _grantStashKeyProgressivePerStage(apId:int):void {
            var order:Array = AV.serverData != null && AV.serverData.serverOptions != null
                ? AV.serverData.serverOptions.progressiveStageOrder as Array : null;
            if (order == null || order.length == 0) {
                _logger.log(MOD_NAME, "  grantItem: per-stage progressive stash key — no order");
                return;
            }
            var n:int = AV.sessionData.getItemCount(apId);
            if (n <= 0 || n > order.length) {
                _logger.log(MOD_NAME, "  grantItem: per-stage progressive stash key count " + n + " out of range");
                return;
            }
            var sid:String = String(order[n - 1]);
            AV.sessionData.markStashUnlocked(sid);
            _sessionStashStageProgressiveUnlocks.push(sid);
            _receivedToast.addItem("Received Progressive Stash Key — unlocks " + sid, ItemColors.forApId(apId));
            _logger.log(MOD_NAME, "  → Progressive stash key (per-stage) #" + n + " unlocks " + sid);
        }

        private function _grantStashKeyProgressivePerTile(apId:int):void {
            var order:Array = AV.serverData != null && AV.serverData.serverOptions != null
                ? AV.serverData.serverOptions.progressiveTileOrder as Array : null;
            if (order == null || order.length == 0) {
                _logger.log(MOD_NAME, "  grantItem: per-tile progressive stash key — no order");
                return;
            }
            var n:int = AV.sessionData.getItemCount(apId);
            if (n <= 0 || n > order.length) {
                _logger.log(MOD_NAME, "  grantItem: per-tile progressive stash key count " + n + " out of range");
                return;
            }
            var prefix:String = String(order[n - 1]);
            var count:int = 0;
            var byStrId:Object = AV.serverData.stagesByStrId;
            for (var sid:String in byStrId) {
                if (sid.charAt(0) == prefix) {
                    AV.sessionData.markStashUnlocked(sid);
                    count++;
                }
            }
            _receivedToast.addItem("Received Progressive Stash Key — tile " + prefix
                + " (" + count + " stashes)", ItemColors.forApId(apId));
            _logger.log(MOD_NAME, "  → Progressive stash key (per-tile) #" + n
                + " unlocks tile " + prefix + " (" + count + " stashes)");
        }

        /** Re-apply stash unlocks from received items. Called from
         *  syncWithAP after sessionData.reset() so the unlocked state is
         *  rebuilt from the full item list at every sync. Handles every
         *  stash_key_granularity mode:
         *    off        → no keys exist; every stash is unlocked outright
         *    per_stage  → AP id 1400-1521 (one per stage's loc id)
         *    per_tile   → AP id 1522-1547 (one per prefix in playOrder)
         *    global     → AP id 1561 (master key)
         */
        private function _syncStashLockState():int {
            if (AV.serverData == null) return 0;
            var changes:int = 0;
            var byStrId:Object = AV.serverData.stagesByStrId;
            var opts:* = AV.serverData.serverOptions;

            _logger.log(MOD_NAME, "_syncStashLockState: stashKeyGranularity="
                + (opts != null ? String(opts.stashKeyGranularity) : "?"));

            // Off mode: no keys are issued, so unlock every stash up front
            // and skip the per-mode key scans below.
            if (opts != null && int(opts.stashKeyGranularity) == 0) {
                for (var offSid:String in byStrId) {
                    if (!AV.sessionData.isStashUnlocked(offSid)) {
                        AV.sessionData.markStashUnlocked(offSid);
                        changes++;
                    }
                }
                _logger.log(MOD_NAME, "_syncStashLockState: off mode — unlocked "
                    + changes + " stashes");
                return changes;
            }

            // Per-stage: walk the stageLocIds map, mark each stash whose
            // matching key item id is held.
            var stageLocIdMap:Object = ConnectionManager.stageLocIds;
            if (stageLocIdMap != null) {
                for (var psid:String in stageLocIdMap) {
                    var keyApId:int = 1400 + int(stageLocIdMap[psid]) - 1;
                    if (AV.sessionData.hasItem(keyApId)) {
                        _logger.log(MOD_NAME, "_syncStashLockState: per-stage match "
                            + psid + " (apId=" + keyApId + ")");
                        if (!AV.sessionData.isStashUnlocked(psid)) {
                            AV.sessionData.markStashUnlocked(psid);
                            changes++;
                        }
                    }
                }
            }
            // Per-tile: AP id 1522 + prefix index
            var order:Array = opts != null ? opts.gemPouchPlayOrder as Array : null;
            if (order != null) {
                for (var pi:int = 0; pi < order.length; pi++) {
                    if (!AV.sessionData.hasItem(1522 + pi)) continue;
                    var prefix:String = String(order[pi]);
                    for (var sid:String in byStrId) {
                        if (sid.charAt(0) == prefix && !AV.sessionData.isStashUnlocked(sid)) {
                            AV.sessionData.markStashUnlocked(sid);
                            changes++;
                        }
                    }
                }
            }
            // Global master key
            if (AV.sessionData.hasItem(1561)) {
                for (var msid:String in byStrId) {
                    if (!AV.sessionData.isStashUnlocked(msid)) {
                        AV.sessionData.markStashUnlocked(msid);
                        changes++;
                    }
                }
            }

            // -------- Progressive variants (singleton apIds, count-based) --------
            // Nth received copy unlocks the Nth entry in the starter-first
            // order (progressive*Order in ServerOptions). Build the cumulative
            // unlock set on every sync from getItemCount.
            if (opts != null) {
                var stagOrder:Array = opts.progressiveStageOrder as Array;
                var tileOrder:Array = opts.progressiveTileOrder as Array;

                // Per-stage progressive
                var spProgId:int = int(opts.stashKeyPerStageProgressiveId);
                if (spProgId > 0 && stagOrder != null) {
                    var spN:int = AV.sessionData.getItemCount(spProgId);
                    var spLimit:int = (spN < stagOrder.length) ? spN : stagOrder.length;
                    for (var spi:int = 0; spi < spLimit; spi++) {
                        var ssid:String = String(stagOrder[spi]);
                        if (!AV.sessionData.isStashUnlocked(ssid)) {
                            AV.sessionData.markStashUnlocked(ssid);
                            changes++;
                        }
                    }
                }
                // Per-tile progressive
                var tpProgId:int = int(opts.stashKeyPerTileProgressiveId);
                if (tpProgId > 0 && tileOrder != null) {
                    var tpN:int = AV.sessionData.getItemCount(tpProgId);
                    var tpLimit:int = (tpN < tileOrder.length) ? tpN : tileOrder.length;
                    for (var tpi:int = 0; tpi < tpLimit; tpi++) {
                        var tpfx:String = String(tileOrder[tpi]);
                        for (var stsid:String in byStrId) {
                            if (stsid.charAt(0) == tpfx && !AV.sessionData.isStashUnlocked(stsid)) {
                                AV.sessionData.markStashUnlocked(stsid);
                                changes++;
                            }
                        }
                    }
                }
            }
            return changes;
        }

        private function _syncStageLockState():int {
            if (GV.ppd == null || GV.stageCollection == null || AV.serverData == null) return 0;

            var freeSet:Object = {};
            var freeArr:Array = AV.serverData.freeStages;
            if (freeArr != null) {
                for each (var fsId:String in freeArr) freeSet[fsId] = true;
            }
            var hasToken:Object = {};
            var tokenMap:Object = AV.serverData.tokenMap;
            if (tokenMap != null) {
                for (var apIdStr:String in tokenMap) {
                    if (AV.sessionData.hasItem(int(apIdStr))) hasToken[tokenMap[apIdStr]] = true;
                }
            }
            // Coarse field-token coverage: per-tile (1562 + prefix index)
            // covers all stages with that prefix.
            var opts:* = AV.serverData.serverOptions;
            var order:Array = opts != null ? opts.gemPouchPlayOrder as Array : null;
            if (order != null) {
                for (var pi:int = 0; pi < order.length; pi++) {
                    if (AV.sessionData.hasItem(1562 + pi)) {
                        var prefix:String = String(order[pi]);
                        for (var psid:String in AV.serverData.stagesByStrId) {
                            if (psid.charAt(0) == prefix) hasToken[psid] = true;
                        }
                    }
                }
            }

            // -------- Progressive variants (singleton apIds, count-based) --------
            // Nth received copy unlocks the Nth entry in the starter-first
            // order (progressive*Order in ServerOptions).
            if (opts != null) {
                var stagOrderFs:Array = opts.progressiveStageOrder as Array;
                var tileOrderFs:Array = opts.progressiveTileOrder as Array;

                var fsProgId:int = int(opts.fieldTokenPerStageProgressiveId);
                if (fsProgId > 0 && stagOrderFs != null) {
                    var fsN:int = AV.sessionData.getItemCount(fsProgId);
                    var fsLimit:int = (fsN < stagOrderFs.length) ? fsN : stagOrderFs.length;
                    for (var fsi:int = 0; fsi < fsLimit; fsi++) {
                        hasToken[String(stagOrderFs[fsi])] = true;
                    }
                }
                var ftProgId:int = int(opts.fieldTokenPerTileProgressiveId);
                if (ftProgId > 0 && tileOrderFs != null) {
                    var ftN:int = AV.sessionData.getItemCount(ftProgId);
                    var ftLimit:int = (ftN < tileOrderFs.length) ? ftN : tileOrderFs.length;
                    for (var fti:int = 0; fti < ftLimit; fti++) {
                        var ftPfx:String = String(tileOrderFs[fti]);
                        for (var ftSid:String in AV.serverData.stagesByStrId) {
                            if (ftSid.charAt(0) == ftPfx) hasToken[ftSid] = true;
                        }
                    }
                }
            }

            // Mirror coarse / progressive coverage into AV.sessionData.tokensByStrId
            // so FieldLogicEvaluator and downstream readers see the same unlocked
            // set after a syncWithAP() (which calls reset() and then onItem(), and
            // onItem only marks direct per-stage tokenMap entries).
            for (var htSid:String in hasToken) {
                if (hasToken[htSid] == true)
                    AV.sessionData.markFieldTokenHeld(htSid);
            }

            var changes:int = 0;
            var metas:Array = GV.stageCollection.stageMetas;
            for (var i:int = 0; i < metas.length; i++) {
                var meta:* = metas[i];
                if (meta == null) continue;
                var sid:String = meta.strId;
                var shouldUnlock:Boolean = (freeSet[sid] == true) || (hasToken[sid] == true);
                var xp:int = GV.ppd.stageHighestXpsJourney[meta.id].g();
                if (shouldUnlock && xp < 0) {
                    _stageUnlocker.unlockStage(sid);
                    changes++;
                } else if (!shouldUnlock && xp == 0) {
                    _stageUnlocker.lockStage(sid);
                    changes++;
                }
            }
            return changes;
        }

        private function syncWithAP(items:Array):void {
            if (GV.ppd == null) {
                _pendingSyncItems = items;
                _logger.log(MOD_NAME, "syncWithAP: GV.ppd null, deferring sync (" + items.length + " items)");
                return;
            }
            _pendingSyncItems = null;

            // Suppress per-item toasts during the bulk-grant — the OfflineItemsPanel
            // will display the newly-granted set instead.
            if (_receivedToast != null) _receivedToast.setSuppressed(true);

            try {

            if (_progressionBlocker != null) _progressionBlocker.resetGrants();

            var apSkills:Object = {};
            var apTraits:Object = {};
            var apXpTotal:int   = 0;
            var apTalismans:Array  = [];
            var apShadowCores:Array = [];

            // Rebuild tracker state from the full item list.  Stage tokens
            // are reflected via AV.sessionData.hasItem now (used by
            // _syncStageLockState below); no need to track them separately.
            AV.sessionData.reset();

            // Diagnostic dump: list every AP item id received in the full sync.
            var receivedDump:String = "";
            for each (var dumpItem:Object in items) {
                receivedDump += String(int(dumpItem.item)) + ",";
            }
            _logger.log(MOD_NAME, "syncWithAP: full-sync received items: ["
                + receivedDump + "]  (count=" + items.length + ")");

            for each (var item:Object in items) {
                var apId:int = item.item;
                AV.sessionData.onItem(apId);

                if (apId >= 700 && apId <= 723) {
                    apSkills[apId - 700] = true;
                } else if (apId >= 800 && apId <= 814) {
                    apTraits[apId - 800] = true;
                } else if (apId >= 1100 && apId <= 1199) {
                    apXpTotal += _levelUnlocker.levelsForApId(apId);
                } else if ((apId >= 900 && apId <= 952) || (apId >= 1200 && apId <= 1246)) {
                    apTalismans.push(apId);
                } else if ((apId >= 1000 && apId <= 1016) || (apId >= 1300 && apId <= 1351)) {
                    apShadowCores.push(apId);
                }
                // Stage tokens fall through — they're tracked via AV.sessionData.
            }

            // Yaml `starting_overcrowd: true` precollects Overcrowd Battle
            // Trait (apId 803) on the apworld side. Materialize the grant
            // defensively in case the AP server doesn't replay precollected
            // items via ReceivedItems on every connect path — keeps logic
            // (AV.sessionData.hasItem), _apGrantedTraits, and gainedBattleTraits
            // all in sync with the playable state.
            if (AV.serverData.serverOptions.startingOvercrowd && !apTraits[3]) {
                apTraits[3] = true;
                AV.sessionData.onItem(803);
            }

            // --- Skills ---
            var skillChanges:int = 0;
            for (var i:int = 0; i < 24; i++) {
                var shouldHaveSkill:Boolean = apSkills[i] == true;
                if (shouldHaveSkill && _progressionBlocker != null)
                    _progressionBlocker.markSkillGranted(i);
                if (GV.ppd.gainedSkillTomes[i] != shouldHaveSkill) {
                    GV.ppd.gainedSkillTomes[i] = shouldHaveSkill;
                    if (shouldHaveSkill) {
                        GV.ppd.setSkillLevel(i, Math.max(GV.ppd.getSkillLevel(i), 0));
                    } else {
                        GV.ppd.setSkillLevel(i, -1);
                    }
                    skillChanges++;
                }
            }
            // Retroactive trigger: existing saves that crossed the 5-skill threshold
            // before this fix shipped won't get a fresh unlockSkill() call.
            _skillUnlocker.maybeFireRegainingKnowledge();

            // --- Traits ---
            var traitChanges:int = 0;
            for (var j:int = 0; j < 15; j++) {
                var shouldHaveTrait:Boolean = apTraits[j] == true;
                if (shouldHaveTrait && _progressionBlocker != null)
                    _progressionBlocker.markTraitGranted(j);
                if (GV.ppd.gainedBattleTraits[j] != shouldHaveTrait) {
                    GV.ppd.gainedBattleTraits[j] = shouldHaveTrait;
                    if (shouldHaveTrait) {
                        GV.ppd.selectedBattleTraitLevels[j].s(
                            Math.max(GV.ppd.selectedBattleTraitLevels[j].g(), 0));
                    }
                    traitChanges++;
                }
            }

            // --- Stages --- (unified lock/unlock logic, also handles free stages)
            var stageChanges:int = _syncStageLockState();

            // --- Stashes --- (re-apply unlocks from received key items, all granularities)
            var stashChanges:int = _syncStashLockState();

            // Diagnostic dump: list every stash currently marked unlocked.
            var unlockedDump:String = "";
            for (var dsid:String in AV.sessionData.unlockedStashesByStrId) {
                if (AV.sessionData.unlockedStashesByStrId[dsid] == true)
                    unlockedDump += dsid + ",";
            }
            _logger.log(MOD_NAME, "syncWithAP: unlockedStashesByStrId after sync: ["
                + unlockedDump + "]");

            // --- Wizard levels ---
            _levelUnlocker.bonusWizardLevel = apXpTotal;
            _levelUnlocker.applyBonusLevels();

            // --- Talisman fragments ---
            _talismanUnlocker.syncTalismans(apTalismans);

            // --- Progression talisman: unlock all 25 slots + socket the set ---
            _talismanUnlocker.applyProgressionSet(AV.serverData.progressionTalismanSet);

            // --- Shadow cores ---
            _shadowCoreUnlocker.syncShadowCores(apShadowCores);

            // --- Restore previously-checked achievements --- (lost-save recovery)
            // AP's checked_locations list is the source of truth for what this
            // slot has already completed. Restore them locally so the in-game
            // achievement panel shows them as completed rather than out-of-logic.
            // Runs BEFORE reconcileSkillPoints so the SP math sees the restored
            // gainedAchis array.
            var achievementsRestored:int = _achievementUnlocker.restoreCheckedAchievements();

            // --- Reconcile missing location checks --- (lost-network recovery)
            // restoreCheckedAchievements only handles the case where the
            // server already knows a check is done; the reverse — local
            // state says done but server doesn't — was previously stuck.
            // Walk gainedAchis + stageHighestXpsJourney + stageWizStashStauses,
            // diff against _missingLocations, and batch-send the delta.
            // AP server is idempotent on duplicate LocationChecks so this
            // is safe to run on every sync. Runs after restoreCheckedAchievements
            // so any server-side restorations to gainedAchis are included
            // (currently a no-op on that field but keeps the ordering robust).
            var earnedAchiApIds:Array = _achievementUnlocker.scanLocallyEarnedAchievementApIds();
            _connectionManager.reconcileLocationChecks(earnedAchiApIds);

            // --- Restore stage XP --- (lost-save recovery)
            // If a Retrieved came back before sync completed, apply the stored
            // XP arrays here. Late-arriving Retrieved is handled by the
            // onDataStorageRetrieved handler in bind(). Restoring XP changes
            // normalXp, so applyBonusLevels has to recompute to keep the
            // displayed wizard level consistent.
            var stageXpRestored:int = 0;
            if (_apStateSync != null) {
                stageXpRestored = _apStateSync.applyPendingState();
                if (stageXpRestored > 0) {
                    _levelUnlocker.applyBonusLevels();
                }
            }

            // --- Skill points --- (reconcile from canonical state; auto-heals
            // any prior over-deduction from the pre-RC5 bug where the per-
            // achievement suppression re-ran on every MAINMENU/LOADGAME entry)
            _achievementUnlocker.reconcileSkillPoints();

            // (Free-stage unlocking is handled by _syncStageLockState above.)
            _saveManager.saveSlotData();

            // Push the (possibly restored) state back so the snapshot stays
            // current. Idempotent — pushIfChanged hashes the payload.
            if (_apStateSync != null) _apStateSync.pushIfChanged();

            // If achievements were restored, re-sort the panel buckets.
            // _applySortedOrder (inside updateDots) reorders achisByOrder
            // into in-logic / earned / rest buckets based on ach.status —
            // without this, restored achievements stay in their pre-restore
            // bucket and appear misplaced in the panel grid.
            if (achievementsRestored > 0) {
                _refreshAchievementPanel();
            }

            if (_fieldLogicEvaluator != null) _fieldLogicEvaluator.markDirty();
            if (_achievementLogicEvaluator != null) _achievementLogicEvaluator.markDirty();

            _logger.log(MOD_NAME, "AP sync complete — skills:" + skillChanges +
                " traits:" + traitChanges + " stages:" + stageChanges +
                " stashes:" + stashChanges +
                " apWizardLevel:" + _levelUnlocker.bonusWizardLevel +
                " achiRestored:" + achievementsRestored +
                " stageXpRestored:" + stageXpRestored);

            // Hand the full-sync items to the offline-items collector so the grid
            // popup will surface anything new the next time the player is on
            // MAINMENU / SELECTOR. The collector diffs against the persisted
            // seen-set, so re-syncs in future sessions don't re-show old items.
            if (_offlineItemsCollector != null) {
                _offlineItemsCollector.onSyncCompleted(items, _resolveOfflineItemEntry);
            }

            // syncWithAP bypasses grantItem's per-item _maybeSendL5SkillHints
            // call, so trigger it once at the end of the bulk grant. Safe to
            // call even before scout data arrives — guarded inside.
            _maybeSendL5SkillHints();

            } finally {
                // Resume normal toast behavior for any live (index>0) items received later.
                if (_receivedToast != null) _receivedToast.setSuppressed(false);
            }
        }

        // -----------------------------------------------------------------------
        // Save hook — detects battle victories and sends location checks

        private function onSaveSave(e:*):void {
            if (_standalone) return;
            _logger.log(MOD_NAME, "onSaveSave fired — _isConnected=" + _connectionManager.isConnected);
            _connectionManager.checkCompletedLocations();
            _goalManager.check();
        }

        private function onGoalReached():void {
            _connectionManager.sendGoalComplete();
            _saveManager.markSlotCompleted();
        }

        // -----------------------------------------------------------------------
        // DeathLink callbacks

        private function onPlayerDied():void {
            _connectionManager.sendDeathLink(_connectionManager.apSlot);
            // Tally the outgoing DeathLink for the Stats tab (only fires when
            // DeathLink is on and a real death was bounced).
            if (_active && _saveManager != null) _saveManager.incrementDeathLinksSent();
        }

        /**
         * Tally one attempt for the current Journey battle, once its waves have
         * started (robust against pause/unpause, unlike a PLAYING-status edge).
         * Latches _attemptCounted so it fires exactly once per battle instance
         * (re-armed by _initForNewStage on entry and in-place retry). Records the
         * stage in _currentBattleStrId so the outcome + achievements attribute to
         * it. Non-Journey battles latch without recording.
         */
        private function _tryRecordAttempt():void {
            try {
                if (GV.ingameCore == null || GV.ingameController == null
                        || GV.ingameController.core == null) return;
                var core:* = GV.ingameController.core;
                // Wait until the battle has actually begun (wave 0 active); only
                // then is battleMode reliably set.
                if (core.currentWave == null || core.currentWave.g() < 0) return;
                if (int(GV.ingameCore.battleMode) != BattleMode.JOURNEY) {
                    _attemptCounted = true; // don't re-check this battle
                    return;
                }
                var strId:String = (GV.ingameCore.stageMeta != null)
                    ? String(GV.ingameCore.stageMeta.strId) : null;
                if (strId == null) return;
                _currentBattleStrId = strId;
                _attemptCounted     = true;
                if (_saveManager != null) _saveManager.recordStageAttempt(strId);
            } catch (e:Error) {
                _logger.log(MOD_NAME, "_tryRecordAttempt error: " + e.message);
                _attemptCounted = true; // avoid spamming on a broken frame
            }
        }

        /** True if the current battle ended in victory (for win/loss tallying). */
        private function _battleWasWon():Boolean {
            try {
                if (GV.ingameController != null && GV.ingameController.core != null
                        && GV.ingameController.core.ending != null) {
                    return GV.ingameController.core.ending.isBattleWon == true;
                }
            } catch (e:Error) {}
            return false;
        }

        /**
         * Credit one achievement to the current Journey battle's stage, for the
         * Stats tab "Achis" column. Called from the achievement-checked and
         * -skipped hooks (both fire once per achievement earned). No-op outside a
         * tracked battle (e.g. connect-time reconcile).
         */
        private function _creditBattleAchievement():void {
            if (!_active || _currentBattleStrId == null || _saveManager == null) return;
            _saveManager.recordStageAchievement(_currentBattleStrId);
        }

        /**
         * Content for the "Archipelago" tab on the Stats panel. Returns
         *   { summary: [ {name,value,...} ], grid: { columns:[...], rows:[[...]] } }.
         * Extend either section to add more AP stats — the tab renders whatever
         * this returns.
         *
         * The per-level grid lists only "engaged" stages (attempted, cleared, or
         * with achievements), mirroring how vanilla only lists stages with XP.
         * Attempts/Wins/Losses/Achievements come from SaveManager's per-stage
         * tracking (Journey battles); Checks are derived live from game state
         * (journey cleared + wizard-stash opened).
         */
        private function _buildApStatsData():Object {
            var summary:Array = [];
            var dlOn:Boolean = (_saveManager != null && _saveManager.deathLinkEnabled);
            if (dlOn) {
                summary.push({ name: "DeathLinks sent",     value: String(_saveManager.deathLinksSent) });
                summary.push({ name: "DeathLinks received", value: String(_saveManager.deathLinksReceived) });
            } else {
                summary.push({ name: "DeathLink", value: "Turned off", valueColor: 0x999999 });
            }

            // Two-column McStatStrip layout so it renders in the native font like
            // the other tabs: level + compact A/W/L in the wide LEFT field (the
            // one vanilla proves holds long strings), achievements-collected count
            // as the right value.
            var columns:Array = ["Level      Attempts/Wins/Losses", "Achievements Collected"];
            var gridRows:Array = [];
            try {
                var stats:Object = (_saveManager != null) ? _saveManager.stageStats : {};
                var metas:Array = (GV.stageCollection != null) ? GV.stageCollection.stageMetas : null;
                if (metas != null && GV.ppd != null) {
                    for (var i:int = 0; i < metas.length; i++) {
                        var meta:* = metas[i];
                        if (meta == null) continue;
                        var strId:String = String(meta.strId);
                        var id:int = int(meta.id);

                        var st:Object = stats[strId];
                        var attempts:int = (st != null) ? int(st.attempts)     : 0;
                        var wins:int     = (st != null) ? int(st.wins)         : 0;
                        var losses:int   = (st != null) ? int(st.losses)       : 0;
                        var achis:int    = (st != null) ? int(st.achievements) : 0;

                        // "Engaged" = the stage has been touched: cleared its
                        // journey check or opened its stash (live game state), or we
                        // have session data for it. Keeps previously-cleared stages
                        // in the list even before they gain attempt data.
                        var journeyDone:Boolean = (GV.ppd.stageHighestXpsJourney != null)
                            && (id < GV.ppd.stageHighestXpsJourney.length)
                            && GV.ppd.stageHighestXpsJourney[id].g() > 0;
                        var stashExists:Boolean = (GV.wizStashesInModes != null)
                            && (id < GV.wizStashesInModes.length)
                            && (int(GV.wizStashesInModes[id]) != -1);
                        var stashDone:Boolean = stashExists
                            && (GV.ppd.stageWizStashStauses != null)
                            && (id < GV.ppd.stageWizStashStauses.length)
                            && (int(GV.ppd.stageWizStashStauses[id]) != 0); // OPEN or DESTROYED
                        var hasChecks:Boolean = journeyDone || stashDone;

                        if (attempts <= 0 && !hasChecks && achis <= 0) continue; // engaged only

                        // e.g. "W1: 3A/2W/1L"  →  achievements count in the right column.
                        var left:String = strId + ": " + attempts + "A/" + wins + "W/" + losses + "L";
                        gridRows.push([ left, String(achis) ]);
                    }
                }
            } catch (eGrid:Error) {
                _logger.log(MOD_NAME, "_buildApStatsData grid error: " + eGrid.message);
            }

            return { summary: summary, grid: { columns: columns, rows: gridRows } };
        }

        private function onPunishmentReceived(source:String):void {
            var msg:String = "DeathLink from " + source + "!";
            // Received outside a level: it's queued and will apply (after the
            // grace period) once the player is in a level — the wall-clock
            // countdown would be meaningless here, so word it that way instead.
            if (GV.ingameController == null) {
                msg += " Queued — applies when you enter a level.";
            } else {
                var waitMs:int = _deathLinkHandler.nextApplyDelayMs;
                if (waitMs > 0) {
                    msg += " Applies in " + Math.ceil(waitMs / 1000) + "s.";
                }
            }
            _systemToast.addMessage(msg, 0xFFFF4444);
        }

        private function onDeathLinkReceived(source:String):void {
            _deathLinkHandler.queuePunishment(source);
            // Tally the incoming DeathLink for the Stats tab. handleBounced already
            // drops our own echo, so this only counts DeathLinks from other players.
            if (_active && _saveManager != null) _saveManager.incrementDeathLinksReceived();
        }

        /**
         * Toggle DeathLink on/off for this slot.
         * Persists the preference and sends ConnectUpdate to the server.
         * Expose via ScrDebugOptions or a dedicated UI button.
         */
        public function toggleDeathLink():void {
            _saveManager.deathLinkEnabled = !_saveManager.deathLinkEnabled;
            _saveManager.saveSlotData();
            _deathLinkHandler.enabled = _saveManager.deathLinkEnabled;
            var tags:Array = _saveManager.deathLinkEnabled ? ["DeathLink"] : [];
            _connectionManager.sendConnectUpdate(tags);
            _logger.log(MOD_NAME, "DeathLink toggled: " + (_saveManager.deathLinkEnabled ? "ON" : "OFF"));
            _systemToast.addMessage("DeathLink " + (_saveManager.deathLinkEnabled ? "enabled" : "disabled"),
                _saveManager.deathLinkEnabled ? 0xFF88FF88 : 0xFFFFAA44);
        }

        public function get deathLinkEnabled():Boolean { return _saveManager.deathLinkEnabled; }

        // -----------------------------------------------------------------------
        // L5 free skill hints

        /** Standard AP DataStorage key holding all hints visible to this slot. */
        private function _l5HintsStorageKey():String {
            return "_read_hints_" + _connectionManager.myTeam + "_" + _connectionManager.mySlot;
        }

        /**
         * Inspect a Retrieved packet for the _read_hints key and set
         * AV.sessionData.l5HintsSent if any of our 4 L5-prereq skill items
         * are already publicly hinted. Idempotent — only flips false → true.
         *
         * Hint object fields used: receiving_player (our slot owns the item)
         * and item (AP id in our game).
         */
        private function _applyL5HintStateFromKeys(keys:Object):void {
            if (keys == null || AV.sessionData == null) return;
            var key:String = _l5HintsStorageKey();
            if (!keys.hasOwnProperty(key)) return;
            var hints:* = keys[key];
            if (!(hints is Array)) return;
            var mySlot:int = _connectionManager.mySlot;
            for each (var h:Object in hints as Array) {
                if (h == null) continue;
                if (int(h.receiving_player) != mySlot) continue;
                var itemId:int = int(h.item);
                for each (var skillId:int in L5_SKILL_AP_IDS) {
                    if (itemId == skillId) {
                        AV.sessionData.l5HintsSent = true;
                        _logger.log(MOD_NAME, "L5 skill hint already published on server (item "
                            + itemId + ") — suppressing re-send");
                        return;
                    }
                }
            }
        }

        /**
         * If the player now holds the L5 field token AND we haven't already
         * published the free skill-location hints, scout-cache-lookup each
         * missing skill and send a single LocationScouts(hint) packet.
         *
         * Skipped silently when L5 isn't unlocked, when the flag is already
         * set, or when the scout cache hasn't resolved the skill items yet
         * (caller re-invokes on every grantItem / syncWithAP completion).
         */
        private function _maybeSendL5SkillHints():void {
            if (AV.sessionData == null || _connectionManager == null) return;
            if (AV.sessionData.l5HintsSent) return;
            if (!AV.sessionData.tokensByStrId["L5"]) return;

            var ids:Array = [];
            for each (var skillId:int in L5_SKILL_AP_IDS) {
                if (AV.sessionData.hasItem(skillId)) continue;  // already collected — no hint needed
                var locId:int = _connectionManager.findLocationForItem(skillId);
                if (locId > 0) ids.push(locId);
            }
            if (ids.length == 0) {
                // Either every skill already collected (nothing to hint), or
                // scouts haven't landed yet. In the latter case the next
                // grantItem / sync completion will retry.
                return;
            }
            _connectionManager.sendCreateLocationHints(ids);
            AV.sessionData.l5HintsSent = true;
            _logger.log(MOD_NAME, "L5 free skill hints requested for locations: " + ids.join(","));
        }

        // -----------------------------------------------------------------------
        // Helpers

        private function itemName(apId:int):String {
            var skillName:String = _skillUnlocker.getSkillName(apId);
            if (skillName != null) return skillName + " Skill";
            var traitName:String = _traitUnlocker.getTraitName(apId);
            if (traitName != null) return traitName + " Battle Trait";
            var strId:String = AV.serverData.tokenMap[String(apId)];
            if (strId != null) return strId + " Field Token";
            if ((apId >= 900 && apId <= 952) || (apId >= 1200 && apId <= 1246)) {
                return AV.serverData.talismanNameMap[String(apId)];
            }
            if ((apId >= 1000 && apId <= 1016) || (apId >= 1300 && apId <= 1351)) {
                return AV.serverData.shadowCoreNameMap[String(apId)];
            }
            if (apId >= 2000 && apId <= 2636) {
                var achName:String = _achievementUnlocker.findAchievementNameByApId(apId);
                return achName != null ? achName : ("Achievement #" + apId);
            }
            // Map tiles
            if (apId >= 600 && apId <= 625) {
                return "Map Tile #" + (apId - 600);
            }
            // Gempouches: distinct mode = 626 + index in gemPouchPlayOrder;
            // progressive mode = gemPouchProgressiveId (default 652).
            if (apId >= 626 && apId <= 652) {
                var gpOpts:* = AV.serverData != null ? AV.serverData.serverOptions : null;
                var gpProgId:int = (gpOpts != null) ? int(gpOpts.gemPouchProgressiveId) : 652;
                if (gpProgId <= 0) gpProgId = 652;
                if (apId == gpProgId) return "Progressive Gempouch";
                var gpOrder:Array = (gpOpts != null) ? gpOpts.gemPouchPlayOrder as Array : null;
                var gpIdx2:int = apId - 626;
                if (gpOrder != null && gpIdx2 >= 0 && gpIdx2 < gpOrder.length) {
                    return "Gempouch (" + String(gpOrder[gpIdx2]) + ")";
                }
                return "Gempouch";
            }
            // XP tomes — ranges chosen by the apworld; LevelUnlocker knows the count.
            if (apId >= 1100 && apId <= 1199) {
                if (apId >= 1100 && apId <= 1131) return "Tattered Scroll";
                if (apId >= 1132 && apId <= 1137) return "Worn Tome";
                if (apId >= 1138 && apId <= 1139) return "Ancient Grimoire";
                return "XP Tome";
            }
            // Per-stage Wizard Stash keys (1400-1521 = 122 stages).
            if (apId >= 1400 && apId <= 1521) {
                return "Wizard Stash Key #" + (apId - 1400 + 1);
            }
            // Per-tile Wizard Stash keys (1522-1547 = one per prefix in playOrder).
            if (apId >= 1522 && apId <= 1547) {
                var stashTilePrefix:String = _prefixForTileApId(apId, 1522);
                if (stashTilePrefix != null && stashTilePrefix.length > 0) {
                    return "Wizard Stash Tile " + stashTilePrefix + " Key";
                }
                return "Wizard Stash Tile Key (#" + (apId - 1522) + ")";
            }
            // Master Wizard Stash key (1561).
            if (apId == 1561) {
                return "Wizard Stash Master Key";
            }
            // Per-tile field tokens (1562-1587 = one per gemPouchPlayOrder prefix).
            if (apId >= 1562 && apId <= 1587) {
                var tileIdx:int = apId - 1562;
                if (AV.serverData != null && AV.serverData.serverOptions != null) {
                    var order:Array = AV.serverData.serverOptions.gemPouchPlayOrder as Array;
                    if (order != null && tileIdx < order.length) {
                        return String(order[tileIdx]) + " Tile Field Tokens";
                    }
                }
                return "Tile Field Tokens (#" + tileIdx + ")";
            }
            // SP items (1700-1703: 3 fixed bundle tiers + single Skillpoint).
            if (apId >= 1700 && apId <= 1703) {
                return AV.serverData.serverOptions.getSpItemName(apId);
            }
            // Progressive variants — singleton ids from slot_data.
            var prgOpts:* = AV.serverData != null ? AV.serverData.serverOptions : null;
            if (prgOpts != null) {
                if (prgOpts.fieldTokenPerStageProgressiveId > 0
                        && apId == prgOpts.fieldTokenPerStageProgressiveId)
                    return "Progressive Field Token (per-stage)";
                if (prgOpts.fieldTokenPerTileProgressiveId > 0
                        && apId == prgOpts.fieldTokenPerTileProgressiveId)
                    return "Progressive Field Token (per-tile)";
                if (prgOpts.stashKeyPerStageProgressiveId > 0
                        && apId == prgOpts.stashKeyPerStageProgressiveId)
                    return "Progressive Stash Stage Key";
                if (prgOpts.stashKeyPerTileProgressiveId > 0
                        && apId == prgOpts.stashKeyPerTileProgressiveId)
                    return "Progressive Stash Tile Key";
            }
            return null; // let ConnectionManager handle the rest
        }
    }
}
