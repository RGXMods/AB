--=====================================================================================
-- RGX | Annoyance Blocker (AB) — an ad blocker for World of Warcraft.
--
-- Less noise. More gameplay. Successor to RGXBlocks; the duel / party-invite /
-- friend-request / shared-quest decline patterns descend from Leatrix Plus via
-- RGXQoL/RGXBlocks (see README attribution). Everything here only ever
-- *declines* or *hides*; AB never accepts an invite, trade, quest, dialog or
-- any other gameplay action on the player's behalf, and never suppresses
-- security warnings.
--
-- Safety model:
-- - Every blocker defaults OFF. The section master switches default OFF too.
-- - Trusted-player exceptions (friends / guild) fail OPEN when identity
--   cannot be established, unless the explicit "block all" exception is on.
-- - Chat filtering uses ChatFrameUtil message filters (discard-only) and is
--   conditional on the client delivering accessible payloads; under chat
--   messaging lockdown the wrapper simply skips our callback.
-- - Native-backed settings (guild auto-decline, profanity filter, selected
--   sound CVars) remember the player's prior value and restore it when the
--   option is turned off. AB never blanket-restores settings it did not set.
--
-- API evidence (pinned Gethe/wow-ui-source Forever @ 733304ddcbc8d5253be566457fd2e95f59985d76,
-- build 1.60.1.71346; Retail @ 80b603e11a77, Classic Era @ 7ad9be457306):
-- - DUEL_REQUESTED / DUEL_TO_THE_DEATH_REQUESTED payload {playerName}:
--   DuelInfoDocumentation.lua. CancelDuel is a native global (GlobalAPI dump).
-- - PARTY_INVITE_REQUEST payload {name, isTank, isHealer, isDamage,
--   isNativeRealm, isCrossShard, allowMultipleRoles, inviterGUID,
--   questSessionActive}: PartyInfoDocumentation.lua — inviterGUID is arg 8.
--   DeclineGroup is a native global.
-- - GUILD_INVITE_REQUEST {inviter, guildName, ...}: GuildInfoDocumentation.lua.
--   Native SetAutoDeclineGuildInvites/GetAutoDeclineGuildInvites:
--   PlayerScriptDocumentation.lua.
-- - TRADE_SHOW (no payload): TradeInfoDocumentation.lua. CancelTrade native.
-- - READY_CHECK {initiatorName, readyCheckTimeLeft}: PartyInfoDocumentation.lua.
--   C_PartyInfo.ConfirmReadyCheck native (GlobalAPI dump).
-- - CINEMATIC_START {canBeCancelled}: CinematicDocumentation.lua; StopCinematic
--   native there. PLAY_MOVIE -> MovieFrame:FinishMovie (MovieFrame.lua mixin).
-- - ChatFrameUtil.AddMessageEventFilter callbacks receive
--   (chatFrame, event, text, sender, language, channel, ...) and 14 message
--   args; lineID is the 13th callback argument (ChatFrameFilters.lua
--   ProcessFilters, ChatFrameOverrides.lua MessageEventHandler).
-- - Framework event callbacks receive the event name first:
--   callback(event, payload...) (docs/QUICK-START.md "Register Events").
-- - BNGetNumFriendInvites/BNGetFriendInviteInfo/BNDeclineFriendInvite are
--   native globals (GlobalAPI dump); C_BattleNet.GetFriendInviteInfo mirrors.
-- - Localized literals are taken from the running client's globals
--   (ERR_FRIEND_ONLINE_SS etc., consumed by Blizzard ChatFrameOverrides.lua);
--   a missing global disables that one rule instead of guessing English.
--=====================================================================================

local _, addonNS = ...
addonNS = addonNS or {}

local RGX = _G.RGXFramework
local MIN_FRAMEWORK_VERSION = "2.28.6"
if type(RGX) ~= "table" or type(RGX.RequireContract) ~= "function" then
    error("AB requires RGX-Framework " .. MIN_FRAMEWORK_VERSION ..
        " or newer with the RGX contract compatibility handshake. Update RGX-Framework.", 0)
end
RGX:RequireContract("AB", 1, MIN_FRAMEWORK_VERSION)

--------------------------------------------------------------------------------
-- Pure logic (no WoW calls: offline-testable)
--------------------------------------------------------------------------------

local ABLogic = addonNS.ABLogic or {}
addonNS.ABLogic = ABLogic

-- Section registry. `primary` is enabled automatically when a section is
-- turned on from the home grid so a right-click visibly does something.
ABLogic.SECTIONS = {
    {
        key = "duels", title = "Duels", master = "duelsOn", primary = "blockDuels",
        icon = "Interface\\Icons\\INV_Sword_04",
        blurb = "Stop duel requests before they interrupt you. Friends and guild members are exempt unless you turn on Block all.",
        debug = "Duel request decisions and exemptions.",
        options = {
            { key = "blockDuels", label = "Decline duel requests", desc = "Cancels incoming duel and duel-to-the-death requests." },
        },
    },
    {
        key = "groups", title = "Groups", master = "groupsOn", primary = "blockPartyInvites",
        icon = "Interface\\Icons\\INV_Misc_GroupLooking",
        blurb = "Control who can pull you into a group. Trusted-player exceptions live on the Social page.",
        debug = "Party, raid and guild invite decisions.",
        options = {
            { key = "blockPartyInvites", label = "Decline party and raid invites", desc = "Declines group invitations from players who are not trusted." },
            { key = "autoDeclineGuildInvites", label = "Auto-decline guild invitations", desc = "Uses Blizzard's native guild-invite auto-decline. Your previous setting is restored when you turn this off." },
        },
    },
    {
        key = "social", title = "Social", master = "socialOn", primary = "blockFriendRequests",
        icon = "Interface\\Icons\\INV_Misc_Horn_01",
        blurb = "Friend requests, trade windows and quest shares from strangers.",
        debug = "Friend, trade and quest-share decisions.",
        options = {
            { key = "blockFriendRequests", label = "Decline Battle.net friend requests", desc = "Automatically declines incoming Battle.net friend invitations." },
            { key = "blockTradeRequests", label = "Cancel trade windows", desc = "Closes trade windows opened by untrusted players. Your own trades with untrusted players close too — add them as friends first." },
            { key = "blockSharedQuests", label = "Decline shared quests from strangers", desc = "Declines quest shares offered by party or raid members who are not trusted." },
        },
    },
    {
        key = "chat", title = "Chat", master = "chatOn", primary = "dedupeRepeats",
        icon = "Interface\\Icons\\INV_Misc_Note_01",
        blurb = "Quiet repeated spam and sorting-room noise without touching real conversation.",
        debug = "Chat filters and duplicate counts.",
        options = {
            { key = "dedupeRepeats", label = "Hide repeated messages", desc = "Within a few seconds, identical lines from the same sender in the same channel appear once." },
            { key = "hideFriendSpam", label = "Hide friend online/offline messages", desc = "Hides system lines announcing friends signing on and off, in your client's language." },
            { key = "profanityFilter", label = "Use Blizzard's profanity filter", desc = "Turns the built-in profanity filter on. Your previous setting is restored when you turn this off." },
        },
    },
    {
        key = "popups", title = "Popups", master = "popupsOn", primary = "declineReadyChecks",
        icon = "Interface\\Icons\\INV_Misc_QuestionMark",
        blurb = "Precise suppression of specific interrupts only. Invite popups are handled instantly by the Duels, Groups and Social sections.",
        debug = "Ready checks and popup closures.",
        options = {
            { key = "declineReadyChecks", label = "Decline ready checks automatically", desc = "Answers every ready check with \"not ready\" and closes the popup. Do not enable this while leading a group." },
        },
    },
    {
        key = "alerts", title = "Alerts", master = "alertsOn", primary = "hideBossEmotes",
        icon = "Interface\\Icons\\INV_Misc_Bell_01",
        blurb = "Hide loud text channels. Center-screen raid warnings from your raid leader are separate and are never touched.",
        debug = "Hidden boss emotes and raid warnings.",
        options = {
            { key = "hideBossEmotes", label = "Hide boss emote text", desc = "Hides monster and boss emote lines in chat." },
            { key = "hideRaidWarnings", label = "Hide raid-warning chat text", desc = "Hides raid-warning lines in the chat frame only." },
        },
    },
    {
        key = "movies", title = "Movies", master = "moviesOn", primary = "skipCinematics",
        icon = "Interface\\Icons\\INV_Misc_Film_01",
        blurb = "Skip what you have already seen. Cinematics the game will not let you cancel are left alone.",
        debug = "Cinematic and movie playback.",
        options = {
            { key = "skipCinematics", label = "Skip in-game cinematics", desc = "Stops cinematics immediately when the game marks them cancellable." },
            { key = "skipMovies", label = "Skip full-screen movies", desc = "Finishes movie playback as soon as it starts." },
        },
    },
    {
        key = "sounds", title = "Sounds", master = "soundsOn", primary = "mutePetSounds",
        icon = "Interface\\Icons\\Spell_Holy_Silence",
        blurb = "Uses Blizzard's own sound settings. Previous values are restored when an option is turned off.",
        debug = "Sound CVar changes and restores.",
        options = {
            { key = "mutePetSounds", label = "Mute pet sounds", desc = "Turns off companion and battle pet sounds (Sound_EnablePetSounds)." },
            { key = "muteEmoteSounds", label = "Mute emote sounds", desc = "Turns off voiced emote sounds (Sound_EnableEmoteSounds)." },
            { key = "muteErrorSpeech", label = "Mute error speech", desc = "Turns off spoken error lines (Sound_EnableErrorSpeech)." },
            { key = "mutePingSounds", label = "Mute ping sounds", desc = "Turns off ping alert sounds where the option exists (Retail and Forever)." },
        },
    },
}

ABLogic.SECTION_BY_KEY = {}
for _, section in ipairs(ABLogic.SECTIONS) do
    ABLogic.SECTION_BY_KEY[section.key] = section
end

local function trim(text)
    return (string.gsub(text or "", "^%s+", ""):gsub("%s+$", ""))
end
ABLogic.Trim = trim

-- "DonnieDice-Realm" -> "donniedice"; nil-safe.
function ABLogic.NormalizeName(name)
    if type(name) ~= "string" or name == "" then return nil end
    local plain = string.match(name, "^[^-]*") or name
    plain = trim(plain)
    if plain == "" then return nil end
    return string.lower(plain)
end

-- Trusted-player decision. friends/guild are normalized-name sets, or nil when
-- that identity source is unavailable. Unavailable identity fails OPEN
-- (trusted) for the enabled exception types, unless blockAll is on.
function ABLogic.IsTrusted(name, friends, guild, trustFriends, trustGuild, blockAll)
    if blockAll then return false end
    if not trustFriends and not trustGuild then return false end
    local normalized = ABLogic.NormalizeName(name)
    if not normalized then return true end -- cannot identify: fail open
    local checked = false
    if trustFriends then
        if friends == nil then return true end -- identity unavailable: fail open
        checked = true
        if friends[normalized] then return true end
    end
    if trustGuild then
        if guild == nil then return true end
        checked = true
        if guild[normalized] then return true end
    end
    if not checked then return true end
    return false
end

-- Build an anchored Lua pattern from a localized %s template. Handles %s and
-- %N$s positional placeholders in any order, plus %% literals. Returns nil
-- when the template has no placeholder (rule stays inactive).
function ABLogic.TemplatePattern(template)
    if type(template) ~= "string" or template == "" then return nil end
    local magic = { ["^"] = true, ["$"] = true, ["("] = true, [")"] = true, ["%"] = true,
        ["."] = true, ["["] = true, ["]"] = true, ["*"] = true, ["+"] = true, ["-"] = true, ["?"] = true }
    local out, found = { "^" }, false
    local i, n = 1, #template
    while i <= n do
        local c = string.sub(template, i, i)
        if c == "%" then
            local j = i + 1
            while j <= n and string.find(string.sub(template, j, j), "%d") do j = j + 1 end
            local after = string.sub(template, j, j)
            if after == "s" and (j > i + 1 or string.sub(template, i + 1, i + 1) == "s" or j > i + 1) then
                out[#out + 1] = "(.*)"
                found = true
                i = j + 1
            elseif string.sub(template, i + 1, i + 1) == "%" then
                out[#out + 1] = "%%"
                i = i + 2
            elseif after == "$" and string.sub(template, j + 1, j + 1) == "s" then
                out[#out + 1] = "(.*)"
                found = true
                i = j + 2
            else
                out[#out + 1] = "%%"
                i = i + 1
            end
        elseif magic[c] then
            out[#out + 1] = "%" .. c
            i = i + 1
        else
            out[#out + 1] = c
            i = i + 1
        end
    end
    if not found then return nil end
    out[#out + 1] = "$"
    return table.concat(out)
end

function ABLogic.MatchesTemplate(text, template)
    if type(text) ~= "string" then return false end
    local pattern = ABLogic.TemplatePattern(template)
    if not pattern then return false end
    return string.match(text, pattern) ~= nil
end

-- Repeated-message signature: event + normalized sender + channel + text.
-- Returns nil for incomplete payloads (caller allows the line).
function ABLogic.Signature(eventKey, sender, channel, text)
    if type(text) ~= "string" or type(sender) ~= "string" or sender == "" then return nil end
    local normalizedText = trim(string.lower(text)):gsub("%s+", " ")
    if normalizedText == "" then return nil end
    return table.concat({
        tostring(eventKey or "?"),
        ABLogic.NormalizeName(sender) or string.lower(sender),
        string.lower(tostring(channel or "")),
        normalizedText,
    }, "|")
end

-- Bounded same-line decision cache + repeat window.
-- Decision(state, lineID, signature, now, windowSeconds, allowedRepeats)
--   -> discard, isNewLine
-- The same lineID always replays the same decision in every chat frame;
-- identical *new* lines are allowed `allowedRepeats` times per window.
function ABLogic.NewDedupeState()
    return { lines = {}, sigs = {}, lineCount = 0 }
end

function ABLogic.DedupeDecision(state, lineID, signature, now, windowSeconds, allowedRepeats)
    if type(state) ~= "table" or not signature then return false, false end
    now = tonumber(now) or 0
    windowSeconds = tonumber(windowSeconds) or 4
    allowedRepeats = tonumber(allowedRepeats) or 1
    if lineID ~= nil and state.lines[lineID] ~= nil then
        return state.lines[lineID], false
    end
    local discard = false
    local entry = state.sigs[signature]
    if entry and (now - entry.t0) <= windowSeconds then
        entry.count = entry.count + 1
        discard = entry.count > allowedRepeats
    else
        state.sigs[signature] = { t0 = now, count = 1 }
        discard = allowedRepeats < 1
    end
    if lineID ~= nil then
        state.lines[lineID] = discard
        state.lineCount = (state.lineCount or 0) + 1
        if state.lineCount > 512 then
            state.lines = {}
            state.lines[lineID] = discard
            state.lineCount = 1
        end
    end
    -- Opportunistic pruning keeps the signature map bounded.
    local sigCount = 0
    for _ in pairs(state.sigs) do sigCount = sigCount + 1 end
    if sigCount > 256 then
        for key, value in pairs(state.sigs) do
            if (now - value.t0) > windowSeconds then state.sigs[key] = nil end
        end
    end
    return discard, true
end

--------------------------------------------------------------------------------
-- Addon declaration (RGX-Framework declarative contract)
--------------------------------------------------------------------------------

local OPTIONS_DEFAULTS = {
    enabled = true,
    duelsOn = false, groupsOn = false, socialOn = false, chatOn = false,
    popupsOn = false, alertsOn = false, moviesOn = false, soundsOn = false,
    blockDuels = false,
    blockPartyInvites = false, autoDeclineGuildInvites = false,
    blockFriendRequests = false, blockTradeRequests = false, blockSharedQuests = false,
    dedupeRepeats = false, hideFriendSpam = false, profanityFilter = false,
    declineReadyChecks = false,
    hideBossEmotes = false, hideRaidWarnings = false,
    skipCinematics = false, skipMovies = false,
    mutePetSounds = false, muteEmoteSounds = false, muteErrorSpeech = false, mutePingSounds = false,
    trustFriends = true, trustGuild = true, blockAll = false,
}

local function addonHandleSlash(self, msg)
    self:HandleSlash(msg)
end

local addon = RGXAddon "AB" {
    brand = "8B1538",
    slash = { "rgxab", handler = addonHandleSlash },
    minimap = false,
    title = "|cff8B1538RGX|r |cffffffff|| Annoyance Blocker|r",

    db = OPTIONS_DEFAULTS,

    onInit = function(self)
        self.ABLogic = ABLogic
        if type(self.db.stats) ~= "table" then
            self.db.stats = {
                duels = 0, partyInvites = 0, friendRequests = 0, trades = 0,
                sharedQuests = 0, readyChecks = 0, chatDuplicates = 0,
                friendSpam = 0, bossEmotes = 0, raidWarnings = 0,
                cinematics = 0, movies = 0,
            }
        end
        self._dedupe = ABLogic.NewDedupeState()
        self._countedLines = {}
        self._nativeApplied = {}
        self._friendOnlinePattern = nil
        self._friendOfflinePattern = nil

        self:BuildOptionsPanel()
        self:RegisterBlockerEvents()
        self:RegisterChatFilters()
        self:RegisterAltSlash()
        self:SyncAllNative()
        -- Sweep pending Battle.net invites once shortly after login.
        if self:OptionOn("social", "blockFriendRequests") then
            self:After(2, function() self:DeclinePendingFriendInvites() end)
        end
        if self.db.OnProfileChanged then
            self.db:OnProfileChanged(function()
                self:SyncAllNative()
                self:RefreshPanel()
            end)
        end
    end,
}

addon.ABLogic = ABLogic

--------------------------------------------------------------------------------
-- WoW-facing helpers (all guarded)
--------------------------------------------------------------------------------

local function safeCall(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, a, b = pcall(fn, ...)
    if not ok then return nil end
    return a, b
end

local function isSecret(value)
    return _G.issecretvalue and _G.issecretvalue(value) == true
end

local function safeText(value)
    if isSecret(value) then return nil end
    if type(value) ~= "string" or value == "" then return nil end
    return value
end

local DEDUPE_EVENTS = {
    "CHAT_MSG_SAY", "CHAT_MSG_YELL", "CHAT_MSG_WHISPER", "CHAT_MSG_BN_WHISPER",
    "CHAT_MSG_CHANNEL", "CHAT_MSG_PARTY", "CHAT_MSG_RAID", "CHAT_MSG_GUILD",
    "CHAT_MSG_OFFICER", "CHAT_MSG_INSTANCE_CHAT",
}

function addon:SectionOn(sectionKey)
    local section = ABLogic.SECTION_BY_KEY[sectionKey]
    if not section or type(self.db) ~= "table" then return false end
    return self.db.enabled ~= false and self.db[section.master] == true
end

function addon:OptionOn(sectionKey, optionKey)
    return self:SectionOn(sectionKey) and self.db[optionKey] == true
end

function addon:Bump(statKey)
    if type(self.db) ~= "table" or type(self.db.stats) ~= "table" then return end
    self.db.stats[statKey] = (self.db.stats[statKey] or 0) + 1
end

-- Count a stat at most once per chat lineID across chat frames; lines
-- without an ID count once per call (bounded by prune).
function addon:BumpOnce(lineID, statKey)
    if lineID == nil then
        self:Bump(statKey)
        return
    end
    local seen = self._countedLines
    if seen[lineID] then return end
    seen[lineID] = true
    local count = 0
    for _ in pairs(seen) do count = count + 1 end
    if count > 512 then self._countedLines = { [lineID] = true } end
    self:Bump(statKey)
end

function addon:BuildTrustedSets(force)
    local now = (type(GetTime) == "function") and GetTime() or 0
    if not force and self._trustedSets and (now - (self._trustedSetsAt or 0)) < 5 then
        return self._trustedSets
    end
    local friends, guild = nil, nil

    local friendSet, anyFriendSource = {}, false
    if _G.C_FriendList and type(_G.C_FriendList.GetNumFriends) == "function"
        and type(_G.C_FriendList.GetFriendInfoByIndex) == "function" then
        anyFriendSource = true
        local ok, num = pcall(_G.C_FriendList.GetNumFriends)
        if ok and type(num) == "number" then
            for i = 1, num do
                local info = safeCall(_G.C_FriendList.GetFriendInfoByIndex, i)
                if type(info) == "table" then
                    local normalized = ABLogic.NormalizeName(safeText(info.name))
                    if normalized then friendSet[normalized] = true end
                end
            end
        end
    end
    -- Battle.net friends' WoW characters (guarded legacy-compatible path).
    if _G.C_BattleNet and type(_G.C_BattleNet.GetFriendNumGameAccounts) == "function" then
        local numFriends = safeCall(_G.C_BattleNet.GetNumBattleNetFriends)
            or safeCall(_G.BNGetNumFriends)
        if type(numFriends) == "number" and numFriends > 0 then
            anyFriendSource = true
            for i = 1, numFriends do
                local accounts = safeCall(_G.C_BattleNet.GetFriendNumGameAccounts, i)
                if type(accounts) == "number" then
                    for j = 1, accounts do
                        local info = safeCall(_G.C_BattleNet.GetFriendGameAccountInfo, i, j)
                        if type(info) == "table" and info.clientProgram == "WoW" then
                            local normalized = ABLogic.NormalizeName(safeText(info.characterName))
                            if normalized then friendSet[normalized] = true end
                        end
                    end
                end
            end
        end
    end
    if anyFriendSource then friends = friendSet end

    if type(_G.IsInGuild) == "function" then
        local inGuild = safeCall(_G.IsInGuild)
        if inGuild == false then
            -- No guild is a known, empty roster, not an unavailable identity:
            -- otherwise every stranger would fail open as trusted.
            guild = {}
        elseif inGuild == true
            and type(_G.GetNumGuildMembers) == "function" and type(_G.GetGuildRosterInfo) == "function" then
            local guildSet = {}
            local total = safeCall(_G.GetNumGuildMembers)
            if type(total) == "number" and total > 0 then
                for i = 1, total do
                    local name, _, _, _, _, _, _, _, online, _, _, _, _, mobile = _G.GetGuildRosterInfo(i)
                    local normalized = ABLogic.NormalizeName(safeText(name))
                    if normalized and online then guildSet[normalized] = true end
                end
                guild = guildSet
            end
        end
    end

    self._trustedSets = { friends = friends, guild = guild }
    self._trustedSetsAt = now
    return self._trustedSets
end

function addon:IsTrusted(name)
    if type(self.db) ~= "table" then return true end
    if self.db.blockAll then return false end
    local sets = self:BuildTrustedSets()
    return ABLogic.IsTrusted(name, sets.friends, sets.guild,
        self.db.trustFriends ~= false, self.db.trustGuild ~= false, false)
end

local function hidePopup(popupID)
    if type(_G.StaticPopup_Hide) == "function" then
        local ok = pcall(_G.StaticPopup_Hide, popupID)
        return ok
    end
    return false
end

function addon:DeclinePendingFriendInvites()
    if not self:OptionOn("social", "blockFriendRequests") then return end
    local getNum, getInfo, decline = _G.BNGetNumFriendInvites, _G.BNGetFriendInviteInfo, _G.BNDeclineFriendInvite
    if type(getNum) ~= "function" or type(getInfo) ~= "function" or type(decline) ~= "function" then
        return
    end
    local num = safeCall(getNum)
    if type(num) ~= "number" then return end
    for i = num, 1, -1 do
        local id = safeCall(getInfo, i)
        if id ~= nil and not isSecret(id) then
            if pcall(decline, id) then self:Bump("friendRequests") end
        end
    end
end

function addon:RegisterBlockerEvents()
    local function active(sectionKey, optionKey)
        return self:OptionOn(sectionKey, optionKey)
    end

    local function blockDuel(name)
        if self:IsTrusted(name) then return end
        if type(_G.CancelDuel) == "function" then pcall(_G.CancelDuel) end
        hidePopup("DUEL_REQUESTED")
        hidePopup("DUEL_TO_THE_DEATH_REQUESTED")
        self:Bump("duels")
    end
    self:RegisterEvent("DUEL_REQUESTED", function(_, name)
        if active("duels", "blockDuels") then blockDuel(safeText(name)) end
    end, "ab_duel")
    self:RegisterEvent("DUEL_TO_THE_DEATH_REQUESTED", function(_, name)
        if active("duels", "blockDuels") then blockDuel(safeText(name)) end
    end, "ab_dueldeath")

    self:RegisterEvent("PARTY_INVITE_REQUEST", function(_, name)
        if not active("groups", "blockPartyInvites") then return end
        local plainName = safeText(name)
        if plainName and not self:IsTrusted(plainName) then
            if type(_G.DeclineGroup) == "function" then pcall(_G.DeclineGroup) end
            hidePopup("PARTY_INVITE")
            hidePopup("PARTY_INVITE_XREALM")
            self:Bump("partyInvites")
        end
    end, "ab_partyinvite")

    self:RegisterEvent("TRADE_SHOW", function()
        if not active("social", "blockTradeRequests") then return end
        local target = safeText(safeCall(_G.UnitName, "npc"))
        if not self:IsTrusted(target) then
            if type(_G.CancelTrade) == "function" then pcall(_G.CancelTrade) end
            self:Bump("trades")
        end
    end, "ab_trade")

    self:RegisterEvent("QUEST_DETAIL", function()
        if not active("social", "blockSharedQuests") then return end
        -- UnitIsPlayer/UnitInParty take a unit token, not a display name.
        local unit = "questnpc"
        local npcName = safeText(safeCall(_G.UnitName, unit))
        if not npcName then return end
        local isPlayer = safeCall(_G.UnitIsPlayer, unit)
        local inGroup = safeCall(_G.UnitInParty, unit) or safeCall(_G.UnitInRaid, unit)
        if isPlayer and inGroup and not self:IsTrusted(npcName) then
            if type(_G.DeclineQuest) == "function" then pcall(_G.DeclineQuest) end
            self:Bump("sharedQuests")
        end
    end, "ab_sharedquest")

    self:RegisterEvent("BN_FRIEND_INVITE_ADDED", function()
        self:DeclinePendingFriendInvites()
    end, "ab_friendreq")

    self:RegisterEvent("READY_CHECK", function()
        if not active("popups", "declineReadyChecks") then return end
        local confirm = (_G.C_PartyInfo and _G.C_PartyInfo.ConfirmReadyCheck) or _G.ConfirmReadyCheck
        if type(confirm) == "function" then
            if pcall(confirm, false) then self:Bump("readyChecks") end
        end
    end, "ab_readycheck")

    self:RegisterEvent("CINEMATIC_START", function(_, canBeCancelled)
        if not active("movies", "skipCinematics") then return end
        if canBeCancelled == false then return end
        if type(_G.StopCinematic) == "function" then
            if pcall(_G.StopCinematic) then self:Bump("cinematics") end
        end
    end, "ab_cinematic")

    self:RegisterEvent("PLAY_MOVIE", function()
        if not active("movies", "skipMovies") then return end
        local frame = _G.MovieFrame
        if frame and type(frame.FinishMovie) == "function" then
            if pcall(function() frame:FinishMovie() end) then self:Bump("movies") end
        end
    end, "ab_movie")
end

--------------------------------------------------------------------------------
-- Chat filters (discard-only; payloads may be secret under lockdown)
--------------------------------------------------------------------------------

-- The client filter registry calls
--   callback(chatFrame, event, text, sender, language, channel, playerName2,
--            specialFlags, zoneChannelID, channelIndex, channelBaseName,
--            unused, lineID, guid)
-- with only the first 14 message args (Blizzard_ChatFrameBase ChatFrameFilters
-- ProcessFilters; ChatFrameOverrides MessageEventHandler).
function addon:ChatFilterCallback(eventKey)
    return function(_, event, text, sender, _, channel, _, _, _, _, _, _, lineID)
        if type(self.db) ~= "table" or self.db.enabled == false then return end
        if isSecret(text) or isSecret(sender) then return end

        if eventKey == "CHAT_MSG_MONSTER_EMOTE" then
            if self:OptionOn("alerts", "hideBossEmotes") then
                self:BumpOnce((not isSecret(lineID)) and lineID or nil, "bossEmotes")
                return true
            end
            return
        end
        if eventKey == "CHAT_MSG_RAID_WARNING" then
            if self:OptionOn("alerts", "hideRaidWarnings") then
                self:BumpOnce((not isSecret(lineID)) and lineID or nil, "raidWarnings")
                return true
            end
            return
        end
        if eventKey == "CHAT_MSG_SYSTEM" then
            if self:OptionOn("chat", "hideFriendSpam") and type(text) == "string" then
                local online = self._friendOnlinePattern
                local offline = self._friendOfflinePattern
                if (online and string.match(text, online)) or (offline and string.match(text, offline)) then
                    self:BumpOnce((not isSecret(lineID)) and lineID or nil, "friendSpam")
                    return true
                end
            end
            return
        end

        if self:OptionOn("chat", "dedupeRepeats") then
            local signature = ABLogic.Signature(eventKey, safeText(sender), safeText(channel), safeText(text))
            if signature then
                local now = (type(GetTime) == "function") and GetTime() or 0
                local discard, isNew = ABLogic.DedupeDecision(
                    self._dedupe, (not isSecret(lineID)) and lineID or nil, signature, now, 4, 1)
                if discard and isNew then self:Bump("chatDuplicates") end
                if discard then return true end
            end
        end
    end
end

function addon:RegisterChatFilters()
    local util = _G.ChatFrameUtil
    if not util or type(util.AddMessageEventFilter) ~= "function" then return end
    self._friendOnlinePattern = ABLogic.TemplatePattern(_G.ERR_FRIEND_ONLINE_SS)
    self._friendOfflinePattern = ABLogic.TemplatePattern(_G.ERR_FRIEND_OFFLINE_S)
    local events = {
        "CHAT_MSG_MONSTER_EMOTE", "CHAT_MSG_RAID_WARNING", "CHAT_MSG_SYSTEM",
    }
    for _, eventKey in ipairs(DEDUPE_EVENTS) do events[#events + 1] = eventKey end
    for _, eventKey in ipairs(events) do
        local ok = pcall(util.AddMessageEventFilter, eventKey, self:ChatFilterCallback(eventKey))
        if not ok then
            -- Older clients may lack an event name; never fail addon load.
        end
    end
end

--------------------------------------------------------------------------------
-- Native-backed settings (remember prior value, restore on disable)
--------------------------------------------------------------------------------

local function cvarBool(name)
    if _G.C_CVar and type(_G.C_CVar.GetCVarBool) == "function" then
        return _G.C_CVar.GetCVarBool(name)
    end
    if type(_G.GetCVarBool) == "function" then
        return _G.GetCVarBool(name)
    end
    return nil
end

local function cvarExists(name)
    if _G.C_CVar and type(_G.C_CVar.GetCVar) == "function" then
        return _G.C_CVar.GetCVar(name) ~= nil
    end
    return false
end

local function setCVarBool(name, value)
    local fn = (_G.C_CVar and _G.C_CVar.SetCVar) or _G.SetCVar
    if type(fn) ~= "function" then return false end
    return pcall(fn, name, value and 1 or 0)
end

-- kind: "bool" (function takes bool) or "cvarOn"/"cvarOff" (CVar target value).
local NATIVE_SPECS = {
    autoDeclineGuildInvites = {
        kind = "bool", priorKey = "_priorGuildAutoDecline", section = "groups",
        available = function() return type(_G.SetAutoDeclineGuildInvites) == "function" end,
        read = function() return _G.GetAutoDeclineGuildInvites and _G.GetAutoDeclineGuildInvites() or nil end,
        set = function(value) _G.SetAutoDeclineGuildInvites(value == true) end,
    },
    profanityFilter = {
        kind = "cvar", cvar = "profanityFilter", onValue = true, priorKey = "_priorProfanityFilter", section = "chat",
        available = function() return cvarExists("profanityFilter") end,
        read = function() return cvarBool("profanityFilter") end,
        set = function(value) setCVarBool("profanityFilter", value) end,
    },
    mutePetSounds = {
        kind = "cvar", cvar = "Sound_EnablePetSounds", onValue = false, priorKey = "_priorPetSounds", section = "sounds",
        available = function() return cvarExists("Sound_EnablePetSounds") end,
        read = function() return cvarBool("Sound_EnablePetSounds") end,
        set = function(value) setCVarBool("Sound_EnablePetSounds", value) end,
    },
    muteEmoteSounds = {
        kind = "cvar", cvar = "Sound_EnableEmoteSounds", onValue = false, priorKey = "_priorEmoteSounds", section = "sounds",
        available = function() return cvarExists("Sound_EnableEmoteSounds") end,
        read = function() return cvarBool("Sound_EnableEmoteSounds") end,
        set = function(value) setCVarBool("Sound_EnableEmoteSounds", value) end,
    },
    muteErrorSpeech = {
        kind = "cvar", cvar = "Sound_EnableErrorSpeech", onValue = false, priorKey = "_priorErrorSpeech", section = "sounds",
        available = function() return cvarExists("Sound_EnableErrorSpeech") end,
        read = function() return cvarBool("Sound_EnableErrorSpeech") end,
        set = function(value) setCVarBool("Sound_EnableErrorSpeech", value) end,
    },
    mutePingSounds = {
        kind = "cvar", cvar = "Sound_EnablePingSounds", onValue = false, priorKey = "_priorPingSounds", section = "sounds",
        available = function() return cvarExists("Sound_EnablePingSounds") end,
        read = function() return cvarBool("Sound_EnablePingSounds") end,
        set = function(value) setCVarBool("Sound_EnablePingSounds", value) end,
    },
}

function addon:NativeOptionAvailable(optionKey)
    local spec = NATIVE_SPECS[optionKey]
    if not spec then return true end
    local ok, result = pcall(spec.available)
    return ok and result == true
end

function addon:SyncNative(optionKey, desiredOn)
    local spec = NATIVE_SPECS[optionKey]
    if not spec then return end
    if not self._nativeApplied then self._nativeApplied = {} end
    if desiredOn then
        if not self._nativeApplied[optionKey] then
            if type(self.db) == "table" and self.db[spec.priorKey] == nil then
                local prior = spec.read()
                if type(prior) == "boolean" then self.db[spec.priorKey] = prior end
            end
            pcall(spec.set, spec.onValue)
            self._nativeApplied[optionKey] = true
        end
    else
        if self._nativeApplied[optionKey] then
            local prior = type(self.db) == "table" and self.db[spec.priorKey] or nil
            if type(prior) == "boolean" then
                pcall(spec.set, prior)
            elseif spec.kind == "bool" then
                pcall(spec.set, false)
            else
                pcall(spec.set, not spec.onValue)
            end
            self._nativeApplied[optionKey] = false
            if type(self.db) == "table" then self.db[spec.priorKey] = nil end
        end
    end
end

function addon:SyncAllNative()
    for optionKey, spec in pairs(NATIVE_SPECS) do
        self:SyncNative(optionKey, self:OptionOn(spec.section, optionKey))
    end
end

--------------------------------------------------------------------------------
-- Options panel (shared RGX controls, BLU-family layout)
--------------------------------------------------------------------------------

function addon:ToggleSection(sectionKey)
    local section = ABLogic.SECTION_BY_KEY[sectionKey]
    if not section then return end
    local turningOn = self.db[section.master] ~= true
    self.db[section.master] = turningOn
    if turningOn and section.primary and self.db[section.primary] ~= true then
        self.db[section.primary] = true
    end
    self:SyncAllNative()
    self:RefreshPanel()
    if not turningOn and self._currentPageId == sectionKey then
        self:SelectPage("general")
    end
end

function addon:SelectPage(id)
    local index = self._tabIndexById[id]
    if not index or not self.panel then return end
    self._currentPageId = id
    self.panel:SelectTab(index)
    self:UpdateNavHighlight()
end

function addon:RefreshPanel()
    if not self.panel then return end
    self.panel:InvalidateAllTabs()
    self.panel:Refresh()
    self:UpdateNavHighlight()
    for _, section in ipairs(ABLogic.SECTIONS) do self:ReportScope(section.key) end
end

function addon:StatsText()
    local stats = type(self.db) == "table" and self.db.stats or {}
    local function n(key) return tostring(tonumber(stats[key]) or 0) end
    return table.concat({
        "Blocked so far: duels " .. n("duels") .. ", party invites " .. n("partyInvites")
            .. ", friend requests " .. n("friendRequests"),
        "Trades " .. n("trades") .. ", shared quests " .. n("sharedQuests")
            .. ", ready checks " .. n("readyChecks"),
        "Repeated chat lines " .. n("chatDuplicates") .. ", friend spam " .. n("friendSpam"),
        "Boss emotes " .. n("bossEmotes") .. ", raid-warning lines " .. n("raidWarnings")
            .. ", cinematics " .. n("cinematics") .. ", movies " .. n("movies"),
    }, "\n")
end

-- Per-section totals for the Activity card. Sounds has no counter, so it is
-- absent here and gets no row.
ABLogic.ACTIVITY_KEYS = {
    duels = { "duels" },
    groups = { "partyInvites" },
    social = { "friendRequests", "trades", "sharedQuests" },
    chat = { "chatDuplicates", "friendSpam" },
    popups = { "readyChecks" },
    alerts = { "bossEmotes", "raidWarnings" },
    movies = { "cinematics", "movies" },
}

function ABLogic.ActivityTotal(stats, sectionKey)
    local keys = ABLogic.ACTIVITY_KEYS[sectionKey]
    if not keys then return nil end
    local total = 0
    for _, key in ipairs(keys) do
        total = total + (tonumber(stats and stats[key]) or 0)
    end
    return total
end

function addon:BuildGeneralTab(frame)
    local UI = assert(_G.RGXFramework:GetUI())
    local canvas = frame._rgxCanvas or frame
    local columns = { UI:CreateColumns(canvas, 2, { gap = 8 }) }
    local flows = {}
    for index, column in ipairs(columns) do
        flows[index] = UI:CreateFlowLayout(column, { gap = 10 })
    end

    local general = UI:CreateCard(columns[1], {
        title = "General", icon = "Interface\\Icons\\Achievement_General",
        switch = {
            storage = self.db, key = "enabled", default = true,
            onChange = function()
                self:SyncAllNative()
                self:RefreshPanel()
            end,
        },
    })
    flows[1]:Add(general, { fill = true })
    general.flow:Add(UI:CreateLabel(general.content, {
        text = "Block unwanted requests, chat spam, popups, cinematics and noise, all independently configurable.",
        size = "small", color = "muted", wrap = true,
    }), { fill = true })
    general.flow:Add(UI:CreateLabel(general.content, {
        text = "Every blocker is off until you enable its section. AB only ever declines or hides - it never accepts anything for you.",
        size = "small", color = "muted", wrap = true,
    }), { fill = true })

    local activity = UI:CreateCard(columns[2], { title = "Activity", icon = "Interface\\Icons\\INV_Misc_Note_05" })
    flows[2]:Add(activity, { fill = true })
    activity.flow:Add(UI:CreateLabel(activity.content, {
        text = "Blocked so far, by section.", size = "small", color = "muted", wrap = true,
    }), { fill = true })
    for _, entry in ipairs(ABLogic.NAV) do
        local section = ABLogic.SECTION_BY_KEY[entry.key]
        local total = ABLogic.ActivityTotal(self.db.stats, entry.key)
        if section and total then
            local row = CreateFrame("Frame", nil, activity.content)
            row:SetHeight(18)
            UI:CreateLabel(row, { text = section.title, size = "normal", color = "normal" }):SetPoint("LEFT", 0, 0)
            local value = UI:CreateLabel(row, {
                text = (self.db[section.master] == true) and tostring(total) or "off",
                size = "normal", color = "normal",
            })
            value:SetPoint("RIGHT", 0, 0)
            if self.db[section.master] ~= true then value:SetTextColor(0.55, 0.55, 0.55) end
            activity.flow:Add(row, { fill = true })
        end
    end

    general:AutoHeight()
    activity:AutoHeight()
    local used = 0
    for _, flow in ipairs(flows) do used = math.max(used, flow:Apply()) end
    frame:SetContentHeight(math.max(330, used + 8))
end

function addon:BuildSectionTab(frame, section)
    local UI = assert(_G.RGXFramework:GetUI())
    local canvas = frame._rgxCanvas or frame
    local columns = { UI:CreateColumns(canvas, section.key == "social" and 2 or 1, { gap = 8 }) }
    local flows = {}
    for index, column in ipairs(columns) do
        flows[index] = UI:CreateFlowLayout(column, { gap = 10 })
    end

    -- The section's master switch lives in the card header, like AQoL and
    -- Professions; the body is tick boxes only.
    local main = UI:CreateCard(columns[1], {
        title = section.title, icon = section.icon,
        switch = {
            storage = self.db, key = section.master, default = false,
            onChange = function(value)
                if value and section.primary and self.db[section.primary] ~= true then
                    self.db[section.primary] = true
                end
                self:SyncAllNative()
                self:RefreshPanel()
                if not value then self:SelectPage("general") end
            end,
        },
    })
    flows[1]:Add(main, { fill = true })
    if section.blurb then
        main.flow:Add(UI:CreateLabel(main.content, {
            text = section.blurb, size = "small", color = "muted", wrap = true,
        }), { fill = true })
    end
    local hiddenOptions = false
    for _, option in ipairs(section.options) do
        if self:NativeOptionAvailable(option.key) then
            main.flow:Add(UI:CreateCheckbox(main.content, option.label, {
                storage = self.db, key = option.key, default = false,
                onChange = function()
                    self:SyncNative(option.key, self:OptionOn(section.key, option.key))
                    self:RefreshPanel()
                end,
            }), { fill = true })
            main.flow:Add(UI:CreateLabel(main.content, {
                text = option.desc, size = "small", color = "muted", wrap = true,
            }), { fill = true })
        else
            hiddenOptions = true
        end
    end
    if hiddenOptions then
        main.flow:Add(UI:CreateLabel(main.content, {
            text = "Some options are not available on this client.", size = "small", color = "muted", wrap = true,
        }), { fill = true })
    end

    if section.key == "social" then
        local side = UI:CreateCard(columns[2], { title = "Trusted players", icon = "Interface\\Icons\\INV_Misc_GroupLooking" })
        flows[2]:Add(side, { fill = true })
        local function exceptionToggle(key, label)
            side.flow:Add(UI:CreateCheckbox(side.content, label, {
                storage = self.db, key = key, default = key ~= "blockAll",
                onChange = function() self:RefreshPanel() end,
            }), { fill = true })
        end
        exceptionToggle("trustFriends", "Never block friends")
        exceptionToggle("trustGuild", "Never block guild members")
        exceptionToggle("blockAll", "Block everyone (ignore exceptions)")
        side.flow:Add(UI:CreateLabel(side.content, {
            text = "Exceptions also apply to Duels and Groups. When a player's identity cannot be checked, AB lets the request through unless Block everyone is on.",
            size = "small", color = "muted", wrap = true,
        }), { fill = true })
        side:AutoHeight()
    end

    main:AutoHeight()
    local used = 0
    for _, flow in ipairs(flows) do used = math.max(used, flow:Apply()) end
    frame:SetContentHeight(used + 8)
end

function addon:DiagnosticsText()
    local version = safeCall(C_AddOns and C_AddOns.GetAddOnMetadata, "AB", "Version")
        or safeCall(_G.GetAddOnMetadata, "AB", "Version") or "unknown"
    local build = type(GetBuildInfo) == "function" and select(4, GetBuildInfo()) or "unknown"
    local lines = {
        "Addon: " .. tostring(version),
        "Framework: " .. tostring(_G.RGXFramework and _G.RGXFramework.version or "unknown"),
        "Client build: " .. tostring(build),
        "Global: " .. (self.db.enabled ~= false and "enabled" or "paused"),
        "",
    }
    for _, section in ipairs(ABLogic.SECTIONS) do
        local state = self.db[section.master] == true and "ON" or "off"
        local active = {}
        for _, option in ipairs(section.options) do
            if self.db[option.key] == true then active[#active + 1] = option.key end
        end
        lines[#lines + 1] = section.title .. ": " .. state
            .. (#active > 0 and (" (" .. table.concat(active, ", ") .. ")") or "")
    end
    lines[#lines + 1] = ""
    lines[#lines + 1] = self:StatsText()
    return table.concat(lines, "\n")
end

-- Diagnostics are session-local. Never write debug state into a blocker profile.
function addon:DebugScopes()
    local list = {}
    for _, section in ipairs(ABLogic.SECTIONS) do
        list[#list + 1] = {
            key = section.key,
            label = section.title,
            description = section.debug or section.blurb,
            default = false,
        }
    end
    return list
end

-- The page is the shared framework debug page, so AB shows the same layout,
-- scopes and master switch as every other RGX addon.
function addon:DebugPageOptions()
    if type(self._debugState) ~= "table" then self._debugState = { enabled = false } end
    return {
        icon = "Interface\\Icons\\INV_Misc_Gear_03",
        scopes = self:DebugScopes(),
        state = self._debugState,
        scopeDefault = false,
        onMasterChange = function(value) self:Print(value and "Debug ON" or "Debug OFF") end,
        onScopeChange = function(key) self:ReportScope(key) end,
    }
end

function addon:ReportScope(key)
    local state = self._debugState
    if not state or not state.enabled or not state[key] then return end
    local section = ABLogic.SECTION_BY_KEY[key]
    local total = ABLogic.ActivityTotal(self.db.stats, key)
    self:Print(section.title .. (self:SectionOn(key) and ": ON" or ": OFF") .. (total and ", blocked: " .. total or ""))
end

-- Debug is a page inside the options panel, reached from the header bug icon,
-- exactly like Terrain Indicator. No popout window, no second navigation tile.
function addon:BuildDebugTab(frame)
    local page = RGX:GetUI():CreateDebugPage(frame, self:DebugPageOptions())
    frame.page = page
    -- Band, gap and the scopes card, plus the page's own inset.
    local rows = math.max(1, math.ceil(#self:DebugScopes() / 2))
    frame:SetContentHeight(10 + 44 + 12 + (42 + 4 + rows * 40 + 12) + 10)
end

--------------------------------------------------------------------------------
-- Navigation block (BLU-family geometry, AB brand colours)
--------------------------------------------------------------------------------

local NAV_TOP, NAV_LEFT, NAV_RIGHT, NAV_TILE_HEIGHT, NAV_GAP, NAV_COLUMNS = 10, 11, 17, 31, 5, 4
local NAV_ROWS = 2
local NAV_MANAGEMENT = 2
local BRAND = { primary = { 0.545, 0.082, 0.220 }, accent = { 0.741, 0.765, 0.780 } }
local NAV_IDLE_FILL = { 19/255, 27/255, 37/255 }
local NAV_IDLE_BORDER = { 43/255, 57/255, 75/255 }
local NAV_IDLE_TEXT = { 201/255, 209/255, 217/255 }

local function NavPrimary(self)
    local brand = self._brand
    if brand and type(brand.Color) == "function" then
        local r, g, b = brand:Color("primary")
        if type(r) == "number" and type(g) == "number" and type(b) == "number" then
            return r, g, b
        end
    end
    return BRAND.primary[1], BRAND.primary[2], BRAND.primary[3]
end

local function ReadableNavText(r, g, b)
    -- Bright global presets already read well on the dark tiles. Lift only a
    -- dark primary (including AB's own #8B1538) toward white for active text;
    -- borders and selected fills keep the exact resolved brand color.
    local luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b
    if luminance >= 0.35 then return r, g, b end
    local lift = 0.45
    return r + (1 - r) * lift, g + (1 - g) * lift, b + (1 - b) * lift
end

-- Navigation order is independent of ABLogic.SECTIONS: tests and saved keys
-- depend on that registry, display position must not.
ABLogic.NAV = {
    { key = "duels", row = 1, col = 1 },
    { key = "groups", row = 1, col = 2 },
    { key = "social", row = 1, col = 3 },
    { key = "popups", row = 1, col = 4 },
    { key = "chat", row = 2, col = 1 },
    { key = "alerts", row = 2, col = 2 },
    { key = "movies", row = 2, col = 3 },
    { key = "sounds", row = 2, col = 4 },
}

-- Pure geometry. Tiles stay 31 high: block height follows the row count
-- instead of BLU's fixed 103 clamp, which would stretch a 2-row block.
function ABLogic.ComputeNavLayout(width)
    width = math.max(1, tonumber(width) or 0)
    local available = math.max(1, width - NAV_LEFT - NAV_RIGHT)
    local pageWidth = math.min(112, available * 112 / 654)
    local categoryX = NAV_LEFT + pageWidth + 17
    local categoryWidth = math.max(1, width - NAV_RIGHT - categoryX)
    local blockHeight = NAV_ROWS * NAV_TILE_HEIGHT + (NAV_ROWS - 1) * NAV_GAP
    local pageHeight = (blockHeight - (NAV_MANAGEMENT - 1) * 2) / NAV_MANAGEMENT
    local tileWidth = math.max(1, (categoryWidth - (NAV_COLUMNS - 1) * NAV_GAP) / NAV_COLUMNS)
    local layout = {
        width = width, height = blockHeight + NAV_TOP * 2, blockHeight = blockHeight,
        rows = NAV_ROWS, tileWidth = tileWidth, tileHeight = NAV_TILE_HEIGHT,
        dividerX = NAV_LEFT + pageWidth + 8,
        management = {
            { id = "general", x = NAV_LEFT, y = -NAV_TOP, width = pageWidth, height = pageHeight },
            { id = "profiles", x = NAV_LEFT, y = -NAV_TOP - (pageHeight + 2), width = pageWidth, height = pageHeight },
        },
        tiles = {},
    }
    for _, entry in ipairs(ABLogic.NAV) do
        layout.tiles[#layout.tiles + 1] = {
            key = entry.key, row = entry.row, col = entry.col,
            x = categoryX + (entry.col - 1) * (tileWidth + NAV_GAP),
            y = -NAV_TOP - (entry.row - 1) * (NAV_TILE_HEIGHT + NAV_GAP),
            width = tileWidth, height = NAV_TILE_HEIGHT,
        }
    end
    return layout
end

function addon:CreateNavButton(parent, text, icon, tooltipBody, onClick)
    local button = CreateFrame("Button", nil, parent, "BackdropTemplate")
    button:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8x8", edgeFile = "Interface\\Buttons\\WHITE8x8", edgeSize = 1 })
    button:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    button.icon = button:CreateTexture(nil, "ARTWORK")
    button.icon:SetSize(16, 16)
    button.icon:SetPoint("LEFT", 6, 0)
    button.icon:SetTexture(icon)
    button.icon:SetDesaturated(true)
    button.label = button:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    button.label:SetFontObject(GameFontNormalSmall)
    local font, _, flags = button.label:GetFont()
    if font then button.label:SetFont(font, 11, flags) end
    button.label:SetWordWrap(false)
    button.label:SetMaxLines(1)
    button.label:SetJustifyH("LEFT")
    button.label:SetPoint("LEFT", button.icon, "RIGHT", 4, 0)
    button.label:SetPoint("RIGHT", -5, 0)
    button.label:SetText(text)
    button:SetScript("OnClick", function(self, mouseButton)
        if onClick then onClick(self, mouseButton) end
    end)
    button:SetScript("OnEnter", function(self)
        self.navigationHover = true
        addon:PaintNavButton(self)
        if GameTooltip then
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:AddLine(text)
            if tooltipBody then GameTooltip:AddLine(tooltipBody, 1, 1, 1, true) end
            local section = ABLogic.SECTION_BY_KEY[self.navSectionKey]
            if section then
                local on = addon.db[section.master] == true
                GameTooltip:AddLine((on and "ON" or "OFF") .. (addon.db.enabled == false and " (paused)" or ""))
                GameTooltip:AddLine("Left-click to open. Right-click to turn " .. (on and "off." or "on."), 1, 1, 1)
            end
            GameTooltip:Show()
        end
    end)
    button:SetScript("OnLeave", function(self)
        self.navigationHover = false
        addon:PaintNavButton(self)
        if GameTooltip then GameTooltip:Hide() end
    end)
    return button
end

function addon:PaintNavButton(button)
    if not button or not button.SetBackdropColor then return end
    local active = button.navId and button.navId == self._currentPageId
    local hover = button.navigationHover
    local on = not button.navSectionKey or self:SectionOn(button.navSectionKey)
    local pr, pg, pb = NavPrimary(self)
    if active then
        button:SetBackdropColor(NAV_IDLE_FILL[1] * 0.82 + pr * 0.18,
            NAV_IDLE_FILL[2] * 0.82 + pg * 0.18, NAV_IDLE_FILL[3] * 0.82 + pb * 0.18, 1)
        button:SetBackdropBorderColor(pr, pg, pb, 1)
    elseif hover then
        button:SetBackdropColor(NAV_IDLE_FILL[1], NAV_IDLE_FILL[2], NAV_IDLE_FILL[3], 1)
        button:SetBackdropBorderColor(pr, pg, pb, 1)
    else
        button:SetBackdropColor(NAV_IDLE_FILL[1], NAV_IDLE_FILL[2], NAV_IDLE_FILL[3], 1)
        button:SetBackdropBorderColor(NAV_IDLE_BORDER[1], NAV_IDLE_BORDER[2], NAV_IDLE_BORDER[3], 1)
    end
    if button.label then
        if active then
            local tr, tg, tb = ReadableNavText(pr, pg, pb)
            button.label:SetTextColor(tr, tg, tb, 1)
        else
            button.label:SetTextColor(NAV_IDLE_TEXT[1], NAV_IDLE_TEXT[2], NAV_IDLE_TEXT[3], on and 1 or 0.5)
        end
    end
    if button.icon then button.icon:SetDesaturated(not on) end
end

function addon:UpdateNavHighlight()
    for _, button in ipairs(self._navButtons or {}) do
        self:PaintNavButton(button)
    end
end

function addon:SetPanelBrand(brand)
    self._brand = brand
    if brand and type(brand.OnChange) == "function" then
        brand:OnChange(function() self:UpdateNavHighlight() end)
    end
end

function addon:BuildNavigation(frame)
    if not self.navFrame then
        self._navButtons = {}
    end
    frame = frame or self.navFrame
    if not frame then return end
    self.navFrame = frame
    if self._navBuilt then
        self:LayoutNavigation()
        return
    end
    self._navBuilt = true

    local divider = frame:CreateTexture(nil, "ARTWORK")
    divider:SetColorTexture(NAV_IDLE_BORDER[1], NAV_IDLE_BORDER[2], NAV_IDLE_BORDER[3], 1)
    self._navDivider = divider

    local UI = assert(_G.RGXFramework:GetUI())
    local function addButton(id, text, icon, tooltip, onClick, sectionKey)
        local button = self:CreateNavButton(frame, text, icon, tooltip, onClick)
        button.navId = id
        button.navSectionKey = sectionKey
        self._navButtons[#self._navButtons + 1] = button
        return button
    end

    addButton("general", "General", "Interface\\Icons\\INV_Misc_Gear_08",
        "Open the general options.", function() self:SelectPage("general") end)
    addButton("profiles", "Profiles", "Interface\\Icons\\Ability_Marksmanship",
        "Create, switch, and manage saved blocker profiles.", function() self:SelectPage("profiles") end)
    for _, entry in ipairs(ABLogic.NAV) do
        local section = ABLogic.SECTION_BY_KEY[entry.key]
        if section then
            addButton(section.key, section.title, section.icon,
                section.blurb, function(_, mouseButton)
                    if mouseButton == "RightButton" then
                        self:ToggleSection(section.key)
                    else
                        self:SelectPage(section.key)
                    end
                end, section.key)
        end
    end

    frame:HookScript("OnSizeChanged", function() self:LayoutNavigation() end)
    self:LayoutNavigation()
end

function addon:LayoutNavigation()
    local frame = self.navFrame
    if not frame then return end
    local width = frame:GetWidth()
    if not width or width <= 0 then return end
    local layout = ABLogic.ComputeNavLayout(width)
    self._navLayout = layout
    if self._navDivider then
        self._navDivider:ClearAllPoints()
        self._navDivider:SetPoint("TOPLEFT", frame, "TOPLEFT", layout.dividerX, -NAV_TOP)
        self._navDivider:SetSize(1, layout.blockHeight)
    end
    for _, button in ipairs(self._navButtons or {}) do
        local entry
        if button.navId == "general" then entry = layout.management[1]
        elseif button.navId == "profiles" then entry = layout.management[2]
        else
            for _, tile in ipairs(layout.tiles) do
                if tile.key == button.navId then entry = tile break end
            end
        end
        if entry then
            button:ClearAllPoints()
            button:SetPoint("TOPLEFT", frame, "TOPLEFT", entry.x, entry.y)
            button:SetSize(entry.width, entry.height)
            button:Show()
        end
    end
    self:UpdateNavHighlight()
end

function addon:BuildOptionsPanel()
    local UI = assert(_G.RGXFramework:GetUI())
    self._currentPageId = "general"
    self._navBuilt = false
    self._navButtons = {}

    local tabs = {
        { id = "general", text = "General", icon = "Interface\\Icons\\INV_Misc_Gear_08",
          content = function(frame) self:BuildGeneralTab(frame) end },
    }
    for _, section in ipairs(ABLogic.SECTIONS) do
        local captured = section
        tabs[#tabs + 1] = {
            id = captured.key, text = captured.title, icon = captured.icon,
            content = function(frame) self:BuildSectionTab(frame, captured) end,
        }
    end
    tabs[#tabs + 1] = {
        id = "profiles", text = "Profiles", icon = "Interface\\Icons\\Ability_Marksmanship",
        content = function(frame)
            UI:CreateProfilesPanel(frame._rgxCanvas or frame, {
                db = self.db,
                title = "Profiles", icon = "Interface\\Icons\\Ability_Marksmanship",
                description = "Create, switch, and manage saved blocker profiles.",
                onChange = function() self:SyncAllNative(); self:RefreshPanel() end,
            })
            frame:SetContentHeight(330)
        end,
    }
    tabs[#tabs + 1] = {
        id = "debug", text = "Debug", icon = "Interface\\AddOns\\RGX-Framework\\media\\debug.tga",
        content = function(frame) self:BuildDebugTab(frame) end,
    }

    local Design = _G.RGXDesign
    local brandObj
    if Design and type(Design.RegisterBrand) == "function" then
        local ok, value = pcall(function() return Design:RegisterBrand("AB", BRAND, nil) end)
        if ok then brandObj = value end
    end
    self:SetPanelBrand(brandObj)
    self._tabIndexById = {}
    for index, tab in ipairs(tabs) do self._tabIndexById[tab.id] = index end
    self.panel = UI:CreateOptionsPanel({
        addonName = "AB",
        addonBrand = brandObj,
        -- No sidebarTitle override: the Settings category label falls back to
        -- this family title, so the addon list reads "RGX | Annoyance Blocker"
        -- like Terrain Indicator, Whisper Invite, Travel Timers and Blocks.
        title = "|cff8B1538RGX|r |cffffffff|| Annoyance Blocker|r",
        icon = "Interface\\AddOns\\AB\\media\\icon.tga",
        subtitle = "Less noise. More gameplay.",
        author = "DonnieDice",
        width = 840,
        height = 690,
        maxPerRow = 6,
        hideTabRow = true,
        openInSettings = true,
        registerInSettings = true,
        closeButton = false,
        bannerHeight = NAV_TOP * 2 + NAV_ROWS * NAV_TILE_HEIGHT + (NAV_ROWS - 1) * NAV_GAP,
        headerAction = {
            icon = "Interface\\AddOns\\RGX-Framework\\media\\debug.tga",
            tooltip = "Open AB diagnostics",
            onClick = function()
                self:SelectPage("debug")
            end,
        },
        theme = BRAND,
        tabs = tabs,
    })

    -- The framework banner frame sits under the panel chrome, so a button
    -- parented to it never sees the mouse. Host the navigation on its own
    -- frame directly over the banner at a higher frame level.
    local banner = self.panel.bannerFrame
    if banner then
        local nav = CreateFrame("Frame", nil, self.panel)
        nav:SetPoint("TOPLEFT", banner, "TOPLEFT", 0, 0)
        nav:SetPoint("TOPRIGHT", banner, "TOPRIGHT", 0, 0)
        nav:SetHeight(banner:GetHeight())
        nav:SetFrameLevel((banner:GetFrameLevel() or 1) + 5)
        nav:EnableMouse(false)
        self.navFrame = nav
        self:BuildNavigation(nav)
    end
end

--------------------------------------------------------------------------------
-- Slash commands: /rgxab (and /ab where Blizzard has not claimed it)
--------------------------------------------------------------------------------

function addon:RegisterAltSlash()
    local locale = type(GetLocale) == "function" and GetLocale() or ""
    if locale == "esES" or locale == "esMX" then return end
    if rawget(_G, "SLASH_AB1") ~= nil then return end
    if type(RGX.RegisterSlashCommand) ~= "function" then return end
    RGX:RegisterSlashCommand("ab", function(msg) self:HandleSlash(msg) end, "RGXAB_ALT")
end

function addon:PrintHelp()
    self:Print("RGX | Annoyance Blocker")
    self:Print("  /rgxab            - open options")
    self:Print("  /rgxab pause      - pause all blockers (native settings restored)")
    self:Print("  /rgxab resume     - resume blockers")
    self:Print("  /rgxab status     - show section states")
    self:Print("  /rgxab diag       - copy a diagnostics report")
    self:Print("  /ab works too, except in esES/esMX where Blizzard owns /ab (raid warning)")
end

function addon:HandleSlash(msg)
    local text = string.lower(trim(tostring(msg or "")))
    if text == "" then
        if self.panel and self.panel.Open then
            local ok = pcall(function() self.panel:Open() end)
            if not ok then self:PrintHelp() end
        else
            self:PrintHelp()
        end
        return
    end
    if text == "help" then
        self:PrintHelp()
    elseif text == "pause" then
        self.db.enabled = false
        self:SyncAllNative()
        self:RefreshPanel()
        self:Print("paused — all blockers off, native settings restored")
    elseif text == "resume" then
        self.db.enabled = true
        self:SyncAllNative()
        self:RefreshPanel()
        self:Print("resumed")
    elseif text == "status" then
        self:Print("global: " .. (self.db.enabled ~= false and "enabled" or "paused"))
        for _, section in ipairs(ABLogic.SECTIONS) do
            self:Print("  " .. section.title .. ": " .. (self.db[section.master] == true and "ON" or "off"))
        end
    elseif text == "diag" then
        -- The debug page no longer carries its own copy button: the report is
        -- part of the shared page layout everywhere, so it lives on the slash
        -- command that every AB user already has.
        local report = self:DiagnosticsText()
        if RGX and type(RGX.ShowExportDialog) == "function" then
            RGX:ShowExportDialog("Annoyance Blocker diagnostics", report)
        else
            self:Print(report)
        end
    else
        self:Print("unknown command '" .. text .. "' - /rgxab help")
    end
end
