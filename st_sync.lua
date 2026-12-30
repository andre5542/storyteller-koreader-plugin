-- SPDX-License-Identifier: AGPL-3.0-or-later

local ButtonDialog = require("ui/widget/buttondialog")
local InfoMessage = require("ui/widget/infomessage")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local _ = require("gettext")

local Locator = require("st_locator")
local AnnotationModel = require("st_annotation_model")
local Models = require("st_models")
local Sidecar = require("st_sidecar")

local Async = require("st_async")

local Sync = {}

local INELIGIBLE = "This book was not downloaded from Storyteller."
local STALE = "This local download is from an older Storyteller file version. Re-download it before syncing."
local AUTH_FAILED = "Storyteller authentication failed. Please relink device."

local VERIFY_OK = "ok"
local VERIFY_STALE = "stale"
local VERIFY_AUTH = "auth"
local VERIFY_TIMEOUT = "timeout"
local VERIFY_TRANSIENT = "transient"
local REMOTE_APPLY_SETTLE_SECONDS = 15
local AUTO_SYNC_DEBOUNCE_SECONDS = 5
local AUTO_SYNC_MIN_INTERVAL_SECONDS = 15
local PROGRESS_AHEAD_THRESHOLD = 0.01
local UNANSWERED_MAX = 8
local REMOTE_CHECK_RETRY_DELAYS = { 0, 2, 5, 10, 20 }
-- A transient verification failure (a dropped connection, a server error, the
-- file changing while it was checked) usually clears in a moment: on a Kindle
-- the first request after Wi-Fi comes back often fails before DNS is up, and
-- the server hashes the whole EPUB for the file probe, which can be slow on a
-- cold cache for a big read-aloud book. Try again before telling the reader.
-- Timeouts are not retried here: they already waited the full socket timeout.
local VERIFY_RETRY_DELAYS = { 2, 5 }

local function show(text)
    UIManager:show(InfoMessage:new{ text = text })
end

local function hasRemotePosition(position)
    return type(position) == "table"
        and type(position.locator) == "table"
        and Models.positionTimestamp(position) > 0
end

local function networkAvailable()
    return NetworkMgr:isConnected()
end

local function shouldShowAutosyncPrompt(reason)
    return reason ~= "suspend"
end

local function locatorTotalProgression(locator)
    local locations = type(locator) == "table" and locator.locations
    local progression = type(locations) == "table" and tonumber(locations.totalProgression)
    if not progression then
        return nil
    end
    return Models.clamp(progression, 0, 1)
end

local function positionTotalProgression(position)
    return type(position) == "table" and locatorTotalProgression(position.locator) or nil
end

local function compareProgress(local_payload, remote)
    local local_progress = positionTotalProgression(local_payload)
    local remote_progress = positionTotalProgression(remote)
    if not local_progress or not remote_progress then
        return "unknown", nil, local_progress, remote_progress
    end
    local delta = remote_progress - local_progress
    if delta > PROGRESS_AHEAD_THRESHOLD then
        return "remote_ahead", delta, local_progress, remote_progress
    elseif delta < -PROGRESS_AHEAD_THRESHOLD then
        return "local_ahead", delta, local_progress, remote_progress
    end
    return "same", delta, local_progress, remote_progress
end

local function currentDocumentPage(ui)
    if not ui or not ui.document or not ui.document.getCurrentPage then
        return nil
    end
    local ok, page = pcall(function()
        return ui.document:getCurrentPage()
    end)
    return ok and page or nil
end

function Sync:logPositionPayload(event_name, payload, extra)
    local data = extra or {}
    data.timestamp = payload and payload.timestamp or data.timestamp
    data.locator = Models.locatorForLog(payload and payload.locator or data.locator)
    data.locator_summary = Models.locatorSummary(payload and payload.locator or data.locator)
    self.plugin.log:info(event_name, data)
end

function Sync:storageFailure(text)
    if not self.storage_error_shown then
        self.storage_error_shown = true
        show(text)
    end
end

function Sync:updateSidecarSyncFields(filepath, timestamp, source, locator)
    local ok = Sidecar:updateSyncFields(filepath, timestamp, source, locator)
    if not ok then
        self.plugin.log:warn("sidecar_sync_update_failed", { source = source })
        self:storageFailure("Could not save the local sync record. Check storage space and access.")
    end
    return ok
end

function Sync:recordLocalPushSuccess(filepath, sidecar, payload)
    local unchanged = (payload.local_revision or 0) == (self.progress_revision or 0)
    local pending = not unchanged and self:hasPendingProgress() and self:pendingPayload(sidecar) or nil
    if not Sidecar:updateSyncFields(filepath, payload.timestamp, "local_push", payload.locator, pending) then
        self.pending_ack = {filepath=filepath, sidecar=sidecar, payload=payload}
        self:storageFailure("Position sent, but its local sync record could not be saved. It will be retried. Check storage space and access.")
        return false
    end
    self.pending_ack = nil
    self.undone = nil
    self.storage_error_shown = false
    if unchanged then self:clearPendingProgress() end
    if self.sidecar and self.filepath == filepath then
        self.sidecar = sidecar
        self.sidecar.last_sync_timestamp = payload.timestamp
        self.last_auto_push_timestamp = Models.nowMs()
        if self:hasPendingProgress() then self:schedulePush() end
    end
    return true
end

function Sync:hasPendingProgress()
    return self.pending_progress_payload ~= nil or self.pending_progress_dirty == true
end

function Sync:capturePendingProgress()
    return {
        payload = self.pending_progress_payload,
        dirty = self.pending_progress_dirty,
        dirty_since = self.pending_progress_dirty_since,
        changed_at = self.pending_progress_changed_at,
    }
end

function Sync:restorePendingProgress(pending)
    pending = pending or {}
    self.pending_progress_payload = pending.payload
    self.pending_progress_dirty = pending.dirty == true
    self.pending_progress_dirty_since = pending.dirty_since
    self.pending_progress_changed_at = pending.changed_at
end

function Sync:clearPendingProgress()
    self.pending_progress_payload = nil
    self.pending_progress_dirty = false
    self.pending_progress_dirty_since = nil
    self.pending_progress_changed_at = nil
end

function Sync:persistPendingProgress()
    if not self.filepath or not self:hasPendingProgress() then return end
    local valid, sidecar = Sidecar:validate(self.filepath, self.plugin.config)
    if not valid then return end
    local payload = self:pendingPayload(sidecar)
    payload.unanswered = #self.unanswered > 0 and self.unanswered or nil
    if not Sidecar:setPendingPosition(self.filepath, payload) then
        self.plugin.log:warn("pending_position_save_failed")
        self:storageFailure("Could not save unsent Storyteller progress. Keep KOReader open and check storage space and access.")
    end
end

function Sync:markPendingProgress()
    self.progress_revision = (self.progress_revision or 0) + 1
    local now = Models.nowMs()
    self:unscheduleRemoteCheck()
    self.pending_progress_payload = nil
    self.pending_progress_dirty = true
    self.pending_progress_dirty_since = self.pending_progress_dirty_since or now
    self.pending_progress_changed_at = now
end

function Sync:pendingPayload(sidecar)
    if self.pending_progress_payload then
        return self.pending_progress_payload
    end
    local timestamp = self.pending_progress_changed_at or Models.nowMs()
    self.pending_progress_payload = self:buildPayload(sidecar, timestamp)
    return self.pending_progress_payload
end

function Sync:comparisonPayload(sidecar)
    if self:hasPendingProgress() then
        return self:pendingPayload(sidecar)
    end
    return self:buildPayload(sidecar, Models.nowMs())
end

-- Every place is sent through here. The server can save one whose reply never
-- arrives (weak Wi-Fi, a timeout, the device going to sleep), so its time is
-- kept until a later reply comes: the server's place is then known as ours.
function Sync:sendPosition(book_uuid, payload)
    if self.unanswered[#self.unanswered] ~= payload.timestamp then
        self.unanswered[#self.unanswered + 1] = payload.timestamp
    end
    if #self.unanswered > UNANSWERED_MAX then table.remove(self.unanswered, 1) end
    local result = self.plugin.api:savePosition(book_uuid, payload.locator, payload.timestamp)
    if result.ok then self.unanswered = {} end
    return result
end

function Sync:sentFromHere(payload, remote_ts)
    if remote_ts <= 0 then return false end
    if payload and tonumber(payload.timestamp) == remote_ts then return true end
    for _, list in ipairs({ self.unanswered, payload and payload.unanswered or {} }) do
        for _, timestamp in ipairs(list) do
            if tonumber(timestamp) == remote_ts then return true end
        end
    end
    return false
end

function Sync:remoteDecision(sidecar, local_payload, remote, source)
    local progress_state, progress_delta, local_progress, remote_progress = compareProgress(local_payload, remote)
    local remote_ts = Models.positionTimestamp(remote)
    local last_ts = tonumber(sidecar and sidecar.last_sync_timestamp) or 0
    if remote_ts > last_ts and self:sentFromHere(local_payload, remote_ts) then last_ts = remote_ts end
    local decision = "local_current"
    local reason = progress_state == "same" and "same_progress" or "unknown_progress"

    -- Reading backward is a legitimate update too. Never rank distance ahead
    -- of a server change we have not acknowledged.
    if remote_ts > last_ts then
        decision = "remote_newer"
        reason = "timestamp"
    elseif progress_state == "remote_ahead" then
        decision = "remote_ahead"
        reason = "progress"
    elseif progress_state == "local_ahead" then
        decision = "local_ahead"
        reason = "progress"
    end

    local details = {
        decision = decision,
        reason = reason,
        source = source,
        progress_state = progress_state,
        progress_delta = progress_delta,
        local_progress = local_progress,
        remote_progress = remote_progress,
        remote_timestamp = remote_ts,
        last_sync_timestamp = last_ts,
        local_locator_summary = Models.locatorSummary(local_payload and local_payload.locator or nil),
        remote_locator_summary = Models.locatorSummary(remote and remote.locator or nil),
    }
    self.plugin.log:info("sync_position_decision", details)
    return decision, details
end

function Sync:checkRemoteBeforeLocalPush(sidecar, payload, reason)
    local remote = self.plugin.api:getPosition(sidecar.book_uuid)
    if remote.ok then
        if hasRemotePosition(remote.data) then
            local decision = self:remoteDecision(sidecar, payload, remote.data, reason or "push")
            if decision == "remote_ahead" and self.undone then
                -- Undo sync choice went back here from that very place.
                return true, { kind = "undone" }
            end
            if decision == "remote_ahead" or decision == "remote_newer" then
                return false, {
                    kind = "remote_conflict",
                    decision = decision,
                    remote = remote.data,
                }
            end
            return true, { kind = decision }
        end
        return true, { kind = "no_remote" }
    end
    if remote.kind == "handled_error" and remote.status == 404 then
        return true, { kind = "no_remote" }
    end
    if remote.kind == "timeout" then
        return false, { kind = "timeout", result = remote }
    end
    if remote.kind == "not_authenticated" then
        return false, { kind = "not_authenticated", result = remote }
    end
    self.plugin.log:warn("autosync_remote_fetch_failed", remote)
    return false, { kind = "fetch_failed", result = remote }
end

function Sync:handlePushRemoteBlock(block, manual, reason, filepath, payload)
    block = block or {}
    if block.kind == "remote_conflict" then
        self:showConflict(block.remote, filepath, payload, block.decision)
    elseif block.kind == "timeout" then
        if manual then
            show("Failed to connect to Storyteller server.")
        elseif shouldShowAutosyncPrompt(reason) then
            self:showTimeoutPrompt()
        end
    elseif block.kind == "not_authenticated" then
        self.autosync_paused_until_reset = true
        show(AUTH_FAILED)
    elseif manual then
        show("Failed to verify Storyteller reading position.")
    end
end

function Sync:handleSaveConflict(sidecar, filepath, payload, source, manual)
    local remote = self.plugin.api:getPosition(sidecar.book_uuid)
    if not remote.ok or not hasRemotePosition(remote.data) then
        if manual then
            show("Failed to push reading position.")
        else
            self.plugin.log:warn("autosync_conflict_fetch_failed", remote)
        end
        return false
    end

    local decision = self:remoteDecision(sidecar, payload, remote.data, source or "save_conflict")
    -- A 409 must be resolved by the reader, never by manufacturing a timestamp.
    local conflict_kind = decision == "remote_ahead" and "remote_ahead" or "remote_newer"
    self:showConflict(remote.data, filepath, payload, conflict_kind)
    return false
end

function Sync:new(plugin)
    local obj = {
        plugin = plugin,
        active = false,
        filepath = nil,
        sidecar = nil,
        pending_progress_payload = nil,
        pending_progress_dirty = false,
        pending_progress_dirty_since = nil,
        pending_progress_changed_at = nil,
        progress_push_task = nil,
        remote_check_task = nil,
        remote_conflict_pending = false,
        autosync_error_dialog = nil,
        conflict_dialog = nil,
        autosync_paused_until_reset = false,
        suppress_progress_capture = false,
        suppressed_progress_logged = false,
        remote_apply_block_until = 0,
        remote_apply_release_task = nil,
        last_auto_push_timestamp = 0,
        unanswered = {},
        last_page = nil,
        generation = 0,
        waiting_owner = {},
    }
    setmetatable(obj, { __index = self })
    return obj
end

function Sync:networkOptions()
    local generation, filepath = self.generation, self:documentFile()
    return {owner=self,key="sync",guard=function()
        return not self.suspended and self.generation == generation and self:documentFile() == filepath
    end, finished=function()
        if self.active and not self.suspended and self:hasPendingProgress() then self:schedulePush() end
    end}
end

function Sync:runNetwork(fn)
    if Async:current() then return fn() end
    local options = self:networkOptions()
    local launch
    launch = function()
        if not options.guard() then return end
        if not self.plugin.api:run(fn, options) then UIManager:scheduleIn(0.1, launch) end
    end
    launch()
end

function Sync:whenConnected(fn)
    return self.plugin.api:whenConnected(fn, self:networkOptions())
end

function Sync:buildPayload(sidecar, timestamp)
    local payload = Locator:build(self.plugin.ui, sidecar, timestamp)
    payload.local_revision = self.progress_revision or 0
    return payload
end

function Sync:documentFile()
    local ui = self.plugin.ui
    return ui and ui.document and ui.document.file
end

function Sync:message(text, silent)
    if not silent then
        show(text)
    end
end

function Sync:validateSidecar(silent)
    local filepath = self:documentFile()
    if not filepath or not self.plugin.config:isLoggedIn() or not self.plugin.config:get("server_url") then
        self:message(INELIGIBLE, silent)
        return nil
    end
    local ok, sidecar, reason = Sidecar:validate(filepath, self.plugin.config)
    if not ok then
        self.plugin.log:info("sync_ineligible", { reason = reason, filepath = filepath })
        self:message(INELIGIBLE, silent)
        return nil
    end
    return sidecar, filepath
end

function Sync:verifyAsset(sidecar, silent)
    local attempt = 1
    local filepath = self:documentFile()
    while true do
        local ok, kind = self:verifyAssetOnce(sidecar, silent)
        local delay = VERIFY_RETRY_DELAYS[attempt]
        if ok or kind ~= VERIFY_TRANSIENT or not delay or not Async:current() then
            if not ok and kind == VERIFY_TRANSIENT then
                self.plugin.log:warn("sync_book_verify_give_up", {
                    book_uuid = sidecar.book_uuid,
                    attempts = attempt,
                })
            end
            return ok, kind
        end
        self.plugin.log:info("sync_book_verify_retry", {
            book_uuid = sidecar.book_uuid,
            attempt = attempt,
            next_delay = delay,
        })
        Async:sleep(delay)
        attempt = attempt + 1
        -- The reader may have opened another book while this one waited.
        if self:documentFile() ~= filepath then return false, VERIFY_TRANSIENT end
    end
end

function Sync:verifyAssetOnce(sidecar, silent)
    local result = self.plugin.api:getBook(sidecar.book_uuid)
    if result.kind == "not_authenticated" then
        self:message(AUTH_FAILED, silent)
        return false, VERIFY_AUTH
    end
    if result.kind == "timeout" then
        self.plugin.log:warn("sync_book_verify_timeout", result)
        return false, VERIFY_TIMEOUT
    end
    if not result.ok or type(result.data) ~= "table" then
        self.plugin.log:warn("sync_book_verify_failed", result)
        if result.kind == "handled_error" and result.status == 404 then
            self:message(STALE, silent)
            return false, VERIFY_STALE
        end
        return false, VERIFY_TRANSIENT
    end
    local fresh, reason, detail = Sidecar:verifyAsset(sidecar, result.data, self.plugin.api, self:documentFile())
    if not fresh then
        if reason ~= VERIFY_STALE then
            self.plugin.log:warn("sync_asset_verify_failed", {
                book_uuid = sidecar.book_uuid,
                format = sidecar.format,
                reason = reason,
                detail = detail,
            })
            if reason == VERIFY_AUTH then self:message(AUTH_FAILED, silent) end
            return false, reason
        end
        self.plugin.log:info("sync_asset_stale", {
            book_uuid = sidecar.book_uuid,
            format = sidecar.format,
        })
        self:message(STALE, silent)
        return false, VERIFY_STALE
    end
    return true, VERIFY_OK
end

function Sync:handleVerifyFailure(kind, manual)
    if kind == VERIFY_TIMEOUT then
        if manual then
            show("Failed to connect to Storyteller server.")
        else
            self:showTimeoutPrompt()
        end
    elseif kind == VERIFY_TRANSIENT then
        if manual then
            show("Failed to verify Storyteller book.")
        end
    elseif kind == VERIFY_AUTH then
        -- verifyAsset already displayed the auth message when not silent.
        if not manual then
            self.autosync_paused_until_reset = true
        end
    elseif kind == VERIFY_STALE then
        if not manual then
            self:stopAuto(false)
        end
    end
end

function Sync:manualSidecar()
    local sidecar, filepath = self:validateSidecar(false)
    if not sidecar then
        return nil
    end
    return sidecar, filepath
end

function Sync:manualPush()
    local sidecar, filepath = self:manualSidecar()
    if not sidecar then
        return
    end
    self:whenConnected(function()
        local msg = InfoMessage:new{ text = "Pushing reading position..." }
        UIManager:show(msg)
        local close_message = Async:trackWidget(msg)
        UIManager:forceRePaint()
        if self:documentFile() ~= filepath then
            close_message()
            show("Failed to push reading position.")
            return
        end
        local valid, fresh_sidecar = Sidecar:validate(filepath, self.plugin.config)
        if not valid then
            close_message()
            show(INELIGIBLE)
            return
        end
        sidecar = fresh_sidecar
        local verified, verify_kind = self:verifyAsset(sidecar, false)
        if not verified then
            close_message()
            self:handleVerifyFailure(verify_kind, true)
            return
        end
        if self:documentFile() ~= filepath then
            close_message()
            show("Failed to push reading position.")
            return
        end
        local payload = self:buildPayload(sidecar)
        local allowed, block = self:checkRemoteBeforeLocalPush(sidecar, payload, "manual_push")
        if not allowed then
            close_message()
            self:handlePushRemoteBlock(block, true, "manual_push", filepath, payload)
            return
        end
        if self:documentFile() ~= filepath then
            close_message()
            show("Failed to push reading position.")
            return
        end
        self:logPositionPayload("position_push_payload", payload, { source = "manual_push" })
        local result = self:sendPosition(sidecar.book_uuid, payload)
        close_message()
        if result.ok then
            self:unschedulePush()
            if self:recordLocalPushSuccess(filepath, sidecar, payload) then show("Reading position pushed.") end
        elseif result.kind == "handled_error" and result.status == 409 then
            self:handleSaveConflict(sidecar, filepath, payload, "manual_push_conflict", true)
        elseif result.kind == "not_authenticated" then
            show(AUTH_FAILED)
        else
            self.plugin.log:warn("manual_push_failed", result)
            show("Failed to push reading position.")
        end
    end)
end

function Sync:manualFetch()
    local sidecar, filepath = self:manualSidecar()
    if not sidecar then
        return
    end
    self:whenConnected(function()
        local msg = InfoMessage:new{ text = "Fetching reading position..." }
        UIManager:show(msg)
        local close_message = Async:trackWidget(msg)
        UIManager:forceRePaint()
        if self:documentFile() ~= filepath then
            close_message()
            show("Failed to fetch reading position.")
            return
        end
        local valid, fresh_sidecar = Sidecar:validate(filepath, self.plugin.config)
        if not valid then
            close_message()
            show(INELIGIBLE)
            return
        end
        sidecar = fresh_sidecar
        local verified, verify_kind = self:verifyAsset(sidecar, false)
        if not verified then
            close_message()
            self:handleVerifyFailure(verify_kind, true)
            return
        end
        local result = self.plugin.api:getPosition(sidecar.book_uuid)
        close_message()
        self.plugin.log:info("manual_fetch_position_result", {
            ok = result.ok,
            kind = result.kind,
            status = result.status,
            timestamp = result.data and result.data.timestamp or nil,
            locator = Models.locatorForLog(result.data and result.data.locator or nil),
            locator_summary = result.data and Models.locatorSummary(result.data.locator) or nil,
        })
        if result.ok and hasRemotePosition(result.data) then
            if self:documentFile() ~= filepath then
                show("Failed to fetch reading position.")
                return
            end
            local applied, precise = self:applyRemote(result.data, filepath)
            if applied then
                if precise then
                    show("Remote position applied.")
                else
                    show("Remote position fetched, but could not be restored precisely.")
                end
            else
                show("Failed to fetch reading position.")
            end
        elseif result.kind == "not_authenticated" then
            show(AUTH_FAILED)
        else
            self.plugin.log:warn("manual_fetch_failed", result)
            show("Failed to fetch reading position.")
        end
    end)
end

-- The device that saved `remote`, or nil when the server can't say: an older
-- one, or one that got another place in the meantime.
function Sync:remoteDevice(remote)
    if remote.device ~= nil then return remote.device or nil end
    remote.device = false
    local sidecar = self.sidecar
    if not Async:current() or not sidecar or not sidecar.book_uuid then return nil end
    local result = self.plugin.api:getProgress(sidecar.book_uuid, sidecar.format or "ebook")
    local data = result.ok and type(result.data) == "table" and result.data or {}
    local saved = AnnotationModel.isoToEpoch(data.modified)
    local name = type(data.device) == "table" and data.device.name
    if Models.isNonEmptyString(name) and saved
            and math.abs(saved - Models.positionTimestamp(remote) / 1000) < 2 then
        remote.device = name:gsub("%s*%(Storyteller%)$", "")
    end
    return remote.device or nil
end

local function describePlace(position, chapter)
    local percent = Models.positionPercent(position)
    return Models.isNonEmptyString(chapter) and percent .. ", " .. chapter or percent
end

function Sync:conflictTitle(remote, local_payload)
    local ok, chapter = pcall(function() return self.plugin.ui.toc:getTocTitleOfCurrentPage() end)
    local saved = Models.formatTimestamp(remote.timestamp)
    return string.format("Go to your place from %s?\n\nThere: %s%s\n\nHere: %s",
        remote.device or "another device",
        describePlace(remote, remote.locator.title),
        saved and "\nSaved " .. saved or "",
        describePlace({ locator = local_payload and local_payload.locator }, ok and chapter))
        .. "\n\nWrong pick? Undo it in Tools > Storyteller."
end

function Sync:closeConflictDialog(dialog)
    if dialog then
        UIManager:close(dialog)
    end
    if not dialog or self.conflict_dialog == dialog then
        self.conflict_dialog = nil
    end
end

function Sync:showConflict(remote, filepath, local_payload, kind)
    if not hasRemotePosition(remote) then
        self.plugin.log:warn("sync_conflict_missing_remote_position", {
            kind = kind,
            remote = type(remote),
        })
        return false
    end
    self:remoteDevice(remote)
    if filepath and self:documentFile() ~= filepath then
        self.plugin.log:warn("sync_conflict_document_changed", { kind = kind })
        return false
    end
    self:closeConflictDialog(self.conflict_dialog)
    self.remote_conflict_pending = true
    local dialog
    dialog = ButtonDialog:new{
        title = self:conflictTitle(remote, local_payload),
        buttons = {
            {{
                text = _("Do nothing"),
                callback = function()
                    self.remote_conflict_pending = false
                    self:rememberOtherPlace(remote)
                    self:clearPendingProgress()
                    Sidecar:setPendingPosition(filepath or self:documentFile(), nil)
                    self:closeConflictDialog(dialog)
                end,
            }},
            {{
                text = _("Use server"),
                callback = function()
                    self.remote_conflict_pending = false
                    self:closeConflictDialog(dialog)
                    if filepath and self:documentFile() ~= filepath then
                        show("Failed to fetch reading position.")
                        return
                    end
                    self:applyRemote(remote, filepath)
                end,
            }},
            {{
                text = _("Keep local and sync"),
                callback = function()
                    self.remote_conflict_pending = false
                    self:closeConflictDialog(dialog)
                    if filepath and self:documentFile() ~= filepath then
                        show("Failed to push reading position.")
                        return
                    end
                    self:rememberOtherPlace(remote)
                    self:pushFreshLocal(filepath)
                end,
            }},
        },
        dismissable = false,
    }
    self.conflict_dialog = dialog
    UIManager:show(dialog)
    return true
end

-- The other device's place, when this device's is kept.
function Sync:rememberOtherPlace(remote)
    Sidecar:setUndoPlace(self:documentFile(), { locator = remote.locator, timestamp = remote.timestamp })
end

function Sync:canUndoChoice()
    return Sidecar:undoPlace(self:documentFile()) ~= nil
end

-- Opens the place that the last sync left behind, whichever side was picked,
-- and sends it like a page turn. The place left now takes its slot, so undoing
-- again comes back here.
function Sync:undoChoice()
    local filepath = self:documentFile()
    local place = Sidecar:undoPlace(filepath)
    if not place then return false end
    -- Right after "Use server" page turns are still ignored; this one counts.
    if self.remote_apply_release_task then
        UIManager:unschedule(self.remote_apply_release_task)
        self.remote_apply_release_task()
    end
    local left = Locator:here(self.plugin.ui)
    if not Locator:go(self.plugin.ui, place) then
        show("Could not go back to the other place.")
        return false
    end
    Sidecar:setUndoPlace(filepath, left)
    if place.timestamp and self.sidecar and place.timestamp > (self.sidecar.last_sync_timestamp or 0) then
        -- After "Do nothing": the other device's place is known now.
        self:updateSidecarSyncFields(filepath, place.timestamp, "undo", place.locator)
        self.sidecar.last_sync_timestamp = place.timestamp
    end
    self.last_page = currentDocumentPage(self.plugin.ui)
    self.plugin.log:info("sync_choice_undone", { page = self.last_page })
    if self.active then
        self.undone = true
        self:markPendingProgress()
        self:schedulePush()
    end
    return true
end

function Sync:pushFreshLocal(filepath)
    if not Async:current() then return self:runNetwork(function() self:pushFreshLocal(filepath) end) end
    local current_file = self:documentFile()
    if filepath and current_file ~= filepath then
        show("Failed to push reading position.")
        return false
    end
    local target_file = filepath or current_file
    if not target_file then
        show("Failed to push reading position.")
        return false
    end
    local ok, sidecar = Sidecar:validate(target_file, self.plugin.config)
    if not ok then
        show(INELIGIBLE)
        return false
    end
    local verified, verify_kind = self:verifyAsset(sidecar, false)
    if not verified then
        self:handleVerifyFailure(verify_kind, true)
        return false
    end
    local payload = self:buildPayload(sidecar, Models.nowMs())
    self:logPositionPayload("position_push_payload", payload, { source = "conflict_keep_local" })
    local result = self:sendPosition(sidecar.book_uuid, payload)
    if result.ok then
        self:unschedulePush()
        if not self:recordLocalPushSuccess(target_file, sidecar, payload) then return false end
        show("Reading position pushed.")
        return true
    end
    self:clearPendingProgress()
    self.pending_progress_payload = payload
    if self.active and self.filepath == target_file then
        self:schedulePush()
    end
    show("Failed to push reading position.")
    return false
end

function Sync:applyRemote(remote, filepath)
    if filepath and self:documentFile() ~= filepath then
        return false, false, { reason = "document_changed" }
    end
    if not hasRemotePosition(remote) then
        return false, false, { reason = "missing_remote_position" }
    end
    local pending_before_apply = self:capturePendingProgress()
    local left = Locator:here(self.plugin.ui)
    self:unschedulePush()
    self.suppress_progress_capture = true
    self.suppressed_progress_logged = false
    self.remote_apply_block_until = Models.nowMs() + REMOTE_APPLY_SETTLE_SECONDS * 1000
    if self.remote_apply_release_task then
        UIManager:unschedule(self.remote_apply_release_task)
    end
    self.remote_apply_release_task = function()
        self.suppress_progress_capture = false
        self.suppressed_progress_logged = false
        self.remote_apply_block_until = 0
        self:clearPendingProgress()
        self.last_page = currentDocumentPage(self.plugin.ui)
        self.plugin.log:info("apply_remote_capture_resumed", {
            last_page = self.last_page,
        })
        self.remote_apply_release_task = nil
    end
    UIManager:scheduleIn(REMOTE_APPLY_SETTLE_SECONDS, self.remote_apply_release_task)

    self.plugin.log:info("apply_remote_begin", {
        timestamp = remote and remote.timestamp or nil,
        locator = Models.locatorForLog(remote and remote.locator or nil),
        locator_summary = Models.locatorSummary(remote and remote.locator or nil),
        document_has_pages = self.plugin.ui and self.plugin.ui.document
            and self.plugin.ui.document.info and self.plugin.ui.document.info.has_pages or nil,
    })
    local applied, precise, diagnostic = Locator:apply(self.plugin.ui, remote)
    self.plugin.log:info("apply_remote_result", {
        applied = applied,
        precise = precise,
        method = diagnostic and diagnostic.method or nil,
        reason = diagnostic and diagnostic.reason or nil,
        target = diagnostic and diagnostic.target or nil,
        attempts = diagnostic and diagnostic.attempts or nil,
        locator_summary = Models.locatorSummary(remote and remote.locator or nil),
    })
    if applied then
        self.undone = nil
        self:clearPendingProgress()
        self:updateSidecarSyncFields(filepath or self:documentFile(), remote.timestamp, "remote_apply", remote.locator)
        if self.sidecar then
            self.sidecar.last_sync_timestamp = remote.timestamp
        end
        if left then Sidecar:setUndoPlace(filepath or self:documentFile(), left) end
    else
        if self.remote_apply_release_task then
            UIManager:unschedule(self.remote_apply_release_task)
            self.remote_apply_release_task = nil
        end
        self.suppress_progress_capture = false
        self.suppressed_progress_logged = false
        self.remote_apply_block_until = 0
        self:restorePendingProgress(pending_before_apply)
        if self.active and self:hasPendingProgress() then
            self:schedulePush()
        end
    end
    return applied, precise
end

function Sync:startAuto()
    self:stopAuto(false)
    if not self.plugin.config:isLoggedIn() or self.plugin.config:get("sync_enabled") ~= true then
        return
    end
    local sidecar, filepath = self:validateSidecar(true)
    if not sidecar then
        return
    end
    self.active = true
    self.filepath = filepath
    self.sidecar = sidecar
    self.autosync_paused_until_reset = false
    self.last_auto_push_timestamp = 0
    self.undone = nil
    self.last_page = currentDocumentPage(self.plugin.ui)
    self.unanswered = {}
    if hasRemotePosition(sidecar.pending_position) then
        self.unanswered = sidecar.pending_position.unanswered or {}
        self.pending_progress_payload = sidecar.pending_position
        self.pending_progress_payload.local_revision = self.progress_revision or 0
    end
    self.generation = self.generation + 1
    local generation = self.generation
    UIManager:nextTick(function()
        if not self.active or self.generation ~= generation or self.filepath ~= filepath then
            return
        end
        if self:hasPendingProgress() then
            self:schedulePush()
        else
            self:scheduleRemoteCheck("start")
        end
    end)
end

function Sync:stopAuto(flush)
    self:persistPendingProgress()
    Async:cancel(self)
    self.pending_ack = nil
    self.active = false
    self.filepath = nil
    self.sidecar = nil
    self:clearPendingProgress()
    self.remote_conflict_pending = false
    self.suppress_progress_capture = false
    self.suppressed_progress_logged = false
    self.remote_apply_block_until = 0
    self.autosync_paused_until_reset = false
    self.generation = self.generation + 1
    self:unschedulePush()
    self:unscheduleRemoteCheck()
    if self.remote_apply_release_task then
        UIManager:unschedule(self.remote_apply_release_task)
        self.remote_apply_release_task = nil
    end
    if self.autosync_error_dialog then
        UIManager:close(self.autosync_error_dialog)
        self.autosync_error_dialog = nil
    end
    self:closeConflictDialog(self.conflict_dialog)
end

function Sync:onPageUpdate(page)
    if not self.active then
        return
    end
    if self.suppress_progress_capture or Models.nowMs() < (self.remote_apply_block_until or 0) then
        self:clearPendingProgress()
        if not self.suppressed_progress_logged then
            self.plugin.log:info("autosync_capture_suppressed", {
                page = page,
                suppress_progress_capture = self.suppress_progress_capture,
                remote_apply_block_until = self.remote_apply_block_until,
            })
            self.suppressed_progress_logged = true
        end
        return
    end
    if page == nil or page == self.last_page then
        return
    end
    self.last_page = page
    self:markPendingProgress()
    self:schedulePush()
end

function Sync:schedulePush()
    if not self.active
        or not self:hasPendingProgress()
        or self.remote_conflict_pending
        or self.autosync_paused_until_reset
        or self.autosync_error_dialog then
        return
    end
    self:unschedulePush()
    local now = Models.nowMs()
    local dirty_since = self.pending_progress_dirty_since or now
    local debounce_at = dirty_since + AUTO_SYNC_DEBOUNCE_SECONDS * 1000
    local throttle_at = (self.last_auto_push_timestamp or 0) + AUTO_SYNC_MIN_INTERVAL_SECONDS * 1000
    local run_at = math.max(debounce_at, throttle_at)
    -- An offline/failed attempt also needs a delay: an expired debounce alone
    -- otherwise reschedules at zero forever and can freeze the UI.
    local delay_seconds = math.max(1, (run_at - now) / 1000)
    self.progress_push_task = function()
        self:runNetwork(function()
            self.progress_push_task = nil
            local pushed = self:pushProgressIfPossible("debounce")
            if not pushed and self.active and self:hasPendingProgress() then
                self:schedulePush()
            end
        end)
    end
    UIManager:scheduleIn(delay_seconds, self.progress_push_task)
end

function Sync:unschedulePush()
    if self.progress_push_task then
        UIManager:unschedule(self.progress_push_task)
        self.progress_push_task = nil
    end
end

function Sync:unscheduleRemoteCheck()
    if self.remote_check_task then
        UIManager:unschedule(self.remote_check_task)
        self.remote_check_task = nil
    end
end

function Sync:scheduleRemoteCheck(reason, attempt, asset_already_verified)
    if not self.active or not self.sidecar
            or self.remote_conflict_pending
            or self.autosync_paused_until_reset
            or self.autosync_error_dialog
            or self:hasPendingProgress() then
        return
    end
    self:unscheduleRemoteCheck()
    reason = reason or "remote_check"
    attempt = attempt or 1
    local delay = REMOTE_CHECK_RETRY_DELAYS[attempt] or REMOTE_CHECK_RETRY_DELAYS[#REMOTE_CHECK_RETRY_DELAYS]
    local generation = self.generation
    local filepath = self.filepath
    self.remote_check_task = function()
        self:runNetwork(function()
            self.remote_check_task = nil
            if not self.active or self.generation ~= generation or self.filepath ~= filepath then
                return
            end
            if self.remote_conflict_pending
                    or self.autosync_paused_until_reset
                    or self.autosync_error_dialog
                    or self:hasPendingProgress() then
                return
            end
            if not networkAvailable() then
                if attempt < #REMOTE_CHECK_RETRY_DELAYS then
                    self.plugin.log:info("remote_check_offline_retry", {
                        reason = reason,
                        attempt = attempt,
                        next_delay = REMOTE_CHECK_RETRY_DELAYS[attempt + 1],
                    })
                    self:scheduleRemoteCheck(reason, attempt + 1, asset_already_verified)
                else
                    self.plugin.log:info("remote_check_offline_give_up", {
                        reason = reason,
                        attempt = attempt,
                    })
                end
                return
            end
            local _, status = self:fetchRemoteIfNewer(asset_already_verified, reason, true)
            if (status == "fetch_failed" or status == "timeout" or status == "transient")
                    and not self.remote_conflict_pending
                    and not self.autosync_error_dialog
                    and attempt < #REMOTE_CHECK_RETRY_DELAYS then
                self.plugin.log:info("remote_check_retry", {
                    reason = reason,
                    attempt = attempt,
                    status = status,
                    next_delay = REMOTE_CHECK_RETRY_DELAYS[attempt + 1],
                })
                self:scheduleRemoteCheck(reason, attempt + 1, asset_already_verified)
            elseif (status == "fetch_failed" or status == "timeout" or status == "transient")
                    and not self.autosync_error_dialog then
                self.plugin.log:warn("remote_check_give_up", {
                    reason = reason,
                    attempt = attempt,
                    status = status,
                })
                if status == "timeout" then
                    self:showTimeoutPrompt()
                end
            end
        end)
    end
    UIManager:scheduleIn(delay, self.remote_check_task)
end

-- Uploads the place saved for a closed book, without touching the reader UI.
-- A conflict stays saved for the next open; it never opens a stale dialog.
-- Answers whether the place is dealt with.
function Sync:sendSavedPlace(filepath, source)
    local api, config, log = self.plugin.api, self.plugin.config, self.plugin.log
    local valid, saved = Sidecar:validate(filepath, config)
    local payload = valid and saved.pending_position
    if not valid or not hasRemotePosition(payload) then return true end
    local book = api:getBook(saved.book_uuid)
    if not book.ok or not Sidecar:verifyAsset(saved, book.data, api, filepath) then return false end
    local remote = api:getPosition(saved.book_uuid)
    if remote.ok and hasRemotePosition(remote.data) then
        local decision = self:remoteDecision(saved, payload, remote.data, source)
        if decision == "remote_ahead" or decision == "remote_newer" then return true end
    elseif not remote.ok and not (remote.kind == "handled_error" and remote.status == 404) then
        return false
    end
    local result = api:savePosition(saved.book_uuid, payload.locator, payload.timestamp)
    -- A 409 is a newer place that arrived meanwhile: the next open asks.
    if not result.ok then return result.status == 409 end
    local latest = Sidecar:read(filepath)
    if latest and latest.pending_position and latest.pending_position.timestamp == payload.timestamp then
        if not Sidecar:updateSyncFields(filepath, payload.timestamp, "local_push", payload.locator) then
            log:warn("sidecar_sync_update_failed")
        end
    end
    return true
end

-- Books closed with a place the server doesn't have yet, by file.
function Sync:rememberWaitingPlace(filepath)
    local waiting = self.plugin.config:get("waiting_places") or {}
    if waiting[filepath] then return end
    waiting[filepath] = true
    self.plugin.config:set("waiting_places", waiting)
end

function Sync:sendWaitingPlaces()
    local config = self.plugin.config
    if self.suspended or not networkAvailable() or not config:isLoggedIn()
            or config:get("sync_enabled") ~= true or next(config:get("waiting_places") or {}) == nil then
        return
    end
    self.plugin.api:run(function()
        local files = {}
        for filepath in pairs(config:get("waiting_places") or {}) do files[#files + 1] = filepath end
        table.sort(files)
        for _, filepath in ipairs(files) do
            -- An open book sends its own place, and asks when it has to.
            if filepath ~= self.filepath and self:sendSavedPlace(filepath, "waiting") then
                local waiting = config:get("waiting_places") or {}
                waiting[filepath] = nil
                config:set("waiting_places", waiting)
            end
        end
    end, { owner = self.waiting_owner, key = "waiting", guard = function() return not self.suspended end })
end

function Sync:onCloseDocument()
    local filepath, sidecar = self.filepath, self.sidecar
    local payload = self:hasPendingProgress() and sidecar and self:pendingPayload(sidecar)
    self:stopAuto(false) -- persist before the reader/document is destroyed
    if not payload then return end
    self:rememberWaitingPlace(filepath)
    self:sendWaitingPlaces()
end

function Sync:onSuspend()
    self.suspended = true
    -- Do not keep the device awake waiting for a server. Resume retries the saved update.
    self:unscheduleRemoteCheck()
    self:unschedulePush()
    self:persistPendingProgress()
    Async:cancel(self)
end

function Sync:onResume()
    self.suspended = false
    self:sendWaitingPlaces()
    if self.active then
        self.autosync_paused_until_reset = false
        if self:hasPendingProgress() then
            self:schedulePush()
        else
            self:scheduleRemoteCheck("resume")
        end
    else
        self:startAuto()
    end
end

function Sync:onNetworkConnected()
    self:sendWaitingPlaces()
    if not self.active or self.remote_conflict_pending
            or self.autosync_paused_until_reset or self.autosync_error_dialog then
        return
    end
    if self:hasPendingProgress() then
        self.last_auto_push_timestamp = 0
        self:schedulePush()
    else
        self:scheduleRemoteCheck("network_connected")
    end
end

-- A book opened here for the first time, still on its first page: there is no
-- place to lose, so nothing to ask.
function Sync:nothingReadHere(sidecar)
    return not tonumber(sidecar.last_sync_timestamp) and not self:hasPendingProgress()
        and currentDocumentPage(self.plugin.ui) == 1
end

function Sync:fetchRemoteIfNewer(asset_already_verified, reason, quiet)
    if not self.active or not self.sidecar then
        return false, "inactive"
    end
    if not networkAvailable() then
        return false, "offline"
    end
    local ok, sidecar, sidecar_reason = Sidecar:validate(self.filepath, self.plugin.config)
    if not ok then
        self.plugin.log:info("autosync_sidecar_invalid", {
            reason = sidecar_reason,
            fetch_reason = reason or "remote_check",
        })
        self.autosync_paused_until_reset = true
        return false, "sidecar_invalid"
    end
    self.sidecar = sidecar
    if not asset_already_verified then
        local verified, verify_kind = self:verifyAsset(sidecar, false)
        if not verified then
            if not quiet or (verify_kind ~= VERIFY_TIMEOUT and verify_kind ~= VERIFY_TRANSIENT) then
                self:handleVerifyFailure(verify_kind, false)
            end
            return false, verify_kind
        end
    end
    local result = self.plugin.api:getPosition(sidecar.book_uuid)
    if result.ok then
        if hasRemotePosition(result.data) then
            local local_payload = self:comparisonPayload(sidecar)
            local decision = self:remoteDecision(sidecar, local_payload, result.data, reason or "remote_check")
            if decision == "remote_ahead" or decision == "remote_newer" then
                if self:nothingReadHere(sidecar) and self:applyRemote(result.data, self.filepath) then
                    self.plugin.log:info("first_open_went_to_remote_position", {})
                    return true, decision
                end
                self:showConflict(result.data, self.filepath, local_payload, decision)
                return true, decision
            end
            return false, decision
        end
        return false, "no_remote"
    elseif result.kind == "timeout" then
        if not quiet then
            self:showTimeoutPrompt()
        end
        return false, "timeout"
    elseif result.kind == "not_authenticated" then
        self.autosync_paused_until_reset = true
        show(AUTH_FAILED)
        return false, "auth"
    elseif result.kind == "handled_error" and result.status == 404 then
        return false, "no_remote"
    else
        self.plugin.log:warn("autosync_fetch_remote_failed", result)
        return false, "fetch_failed"
    end
end

function Sync:pushProgressIfPossible(reason)
    if self.pending_ack then
        local ack = self.pending_ack
        if not self:recordLocalPushSuccess(ack.filepath, ack.sidecar, ack.payload) then return false end
    end
    if not self.active or not self.sidecar then
        return false
    end
    if not self:hasPendingProgress() then
        return false
    end
    local ok, sidecar, sidecar_reason = Sidecar:validate(self.filepath, self.plugin.config)
    if not ok then
        self.plugin.log:info("autosync_sidecar_invalid", {
            reason = sidecar_reason,
            push_reason = reason,
        })
        self.autosync_paused_until_reset = true
        return false
    end
    self.sidecar = sidecar
    if reason == "debounce" then
        self.last_auto_push_timestamp = Models.nowMs()
    end
    if self.remote_conflict_pending or self.autosync_paused_until_reset then
        return false
    end
    if not networkAvailable() then
        self.plugin.log:info("autosync_offline", { reason = reason })
        return false
    end
    local verified, verify_kind = self:verifyAsset(sidecar, false)
    if not verified then
        if shouldShowAutosyncPrompt(reason) then
            self:handleVerifyFailure(verify_kind, false)
        end
        return false
    end

    local payload = self:pendingPayload(sidecar)
    local allowed, block = self:checkRemoteBeforeLocalPush(sidecar, payload, reason)
    if not allowed then
        self:handlePushRemoteBlock(block, false, reason, self.filepath, payload)
        return false
    end
    if self:documentFile() ~= self.filepath then
        return false
    end

    self:logPositionPayload("position_push_payload", payload, { source = "auto_push", reason = reason })
    local result = self:sendPosition(sidecar.book_uuid, payload)
    if result.ok then
        return self:recordLocalPushSuccess(self.filepath, sidecar, payload)
    elseif result.kind == "handled_error" and result.status == 409 then
        return self:handleSaveConflict(sidecar, self.filepath, payload, "auto_push_conflict", false)
    elseif result.kind == "timeout" then
        if shouldShowAutosyncPrompt(reason) then
            self:showTimeoutPrompt()
        end
    elseif result.kind == "not_authenticated" then
        self.autosync_paused_until_reset = true
        show(AUTH_FAILED)
    else
        self.plugin.log:warn("autosync_push_failed", result)
    end
    return false
end

function Sync:showTimeoutPrompt()
    if self.autosync_error_dialog then
        return
    end
    local dialog
    dialog = ButtonDialog:new{
        title = "Could not connect to the Storyteller server.\n\nWhat would you like to do with auto-sync?",
        buttons = {
            {{
                text = _("Try Again"),
                callback = function()
                    UIManager:close(dialog)
                    self.autosync_error_dialog = nil
                    UIManager:nextTick(function()
                        self:runNetwork(function()
                            if self:hasPendingProgress() then
                                self:pushProgressIfPossible("timeout_retry")
                            else
                                self:scheduleRemoteCheck("timeout_retry")
                            end
                        end)
                    end)
                end,
            }},
            {{
                text = _("Ignore This Time"),
                callback = function()
                    UIManager:close(dialog)
                    self.autosync_error_dialog = nil
                    if self:hasPendingProgress() then
                        self:schedulePush()
                    end
                end,
            }},
            {{
                text = _("Pause Until Wake/Open"),
                callback = function()
                    self.autosync_paused_until_reset = true
                    UIManager:close(dialog)
                    self.autosync_error_dialog = nil
                end,
            }},
        },
        dismissable = false,
    }
    self.autosync_error_dialog = dialog
    UIManager:show(dialog)
end

return Sync
