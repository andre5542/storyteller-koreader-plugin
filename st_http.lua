-- SPDX-License-Identifier: AGPL-3.0-or-later

local http = require("socket.http")
local https = require("ssl.https")
local ltn12 = require("ltn12")
local rapidjson = require("rapidjson")
local socketutil = require("socketutil")

local Models = require("st_models")

local Http = {}

local SUCCESS_STATUSES = {
    [200] = true,
    [201] = true,
    [204] = true,
}

local AUTH_ERROR_VALUES = {
    not_authenticated = true,
    unauthorized = true,
}

local function isTimeoutCode(code)
    return code == socketutil.TIMEOUT_CODE
        or code == socketutil.SSL_HANDSHAKE_CODE
        or code == socketutil.SINK_TIMEOUT_CODE
end

local function classifyAuthFailure(status, data)
    if status == 401 then
        return true
    end
    if status == 403 then return false end
    if type(data) == "table" then
        local err = data.error or data.code or data.message
        if type(err) == "string" and AUTH_ERROR_VALUES[string.lower(err)] then
            return true
        end
    end
    return false
end

local function decodeJson(raw_body)
    if not raw_body or raw_body == "" then
        return nil, nil
    end
    local ok, data_or_err = pcall(rapidjson.decode, raw_body)
    if ok and data_or_err ~= nil then
        -- rapidjson represents null as a truthy userdata. SimpleUI and the
        -- plugin's optional fields use Lua nil, not a JSON sentinel.
        local function removeNulls(value)
            if value == rapidjson.null then return nil end
            if type(value) == "table" then
                for key, item in pairs(value) do value[key] = removeNulls(item) end
            end
            return value
        end
        data_or_err = removeNulls(data_or_err)
        return data_or_err, nil
    end
    if ok then
        return nil, "invalid json"
    end
    return nil, data_or_err or "invalid json"
end

local function encodeJson(value)
    local ok, data_or_err = pcall(rapidjson.encode, value)
    if ok and data_or_err then
        return data_or_err, nil
    end
    if ok then
        return nil, "json encode failed"
    end
    return nil, data_or_err or "json encode failed"
end

local function requestJsonBody(body)
    local data, err = encodeJson(body)
    if data then
        return data, nil
    end
    return nil, tostring(err or "json encode failed")
end

local function contentType(headers)
    local value = Models.header(headers, "Content-Type")
    return type(value) == "string" and string.lower(value) or ""
end

local function contentLength(headers)
    local value = Models.header(headers, "Content-Length")
    return tonumber(value)
end

function Http:new(config, log)
    local obj = {
        config = config,
        log = log,
    }
    setmetatable(obj, { __index = self })
    return obj
end

function Http:baseUrl()
    local base_url = self.config:get("server_url")
    if type(base_url) ~= "string" or base_url == "" then
        return nil
    end
    if self.config.normalizeServerUrl then
        local normalized = self.config:normalizeServerUrl(base_url)
        if normalized and normalized ~= "" then
            base_url = normalized
        end
    end
    return base_url
end

function Http:makeUrl(path)
    local base_url = self:baseUrl()
    if not base_url then
        return nil
    end
    return base_url .. path
end

function Http:transportFor(url)
    if url:match("^https://") then
        return https
    end
    return http
end

function Http:request(args)
    local Async = require("st_async")
    if Async:current() then
        return Async:await(function() return self:request(args) end, (args.timeout_total or socketutil.LARGE_TOTAL_TIMEOUT) + 15)
    end
    local path = args.path or ""
    -- args.url reaches an address other than the configured server (the
    -- connection test's storyteller.local probe).
    local url = args.url or self:makeUrl(path)
    if not url then
        return { ok = false, kind = "server_url_missing" }
    end

    local authenticated = args.authenticated ~= false
    local token = args.token or self.config:get("access_token")
    if authenticated and (type(token) ~= "string" or token == "") then
        return { ok = false, kind = "not_authenticated" }
    end

    local headers = {
        ["Accept"] = "application/json",
        ["Accept-Encoding"] = "identity",
    }
    if authenticated then
        headers["Authorization"] = "Bearer " .. token
    end
    if args.probe_hash then
        headers["Accept"] = "application/epub+zip,application/octet-stream"
        headers["Range"] = "bytes=0-0"
    end

    local body_json
    if args.body ~= nil then
        local encoded, err = requestJsonBody(args.body)
        if not encoded then
            return { ok = false, kind = "decode_error", raw_body = tostring(err or "json encode failed") }
        end
        body_json = encoded
        headers["Content-Type"] = "application/json"
        headers["Content-Length"] = tostring(#body_json)
    end

    local sink = {}
    local response_sink = socketutil.table_sink(sink)
    local received, ended = 0, false
    local function bounded_sink(chunk, err)
        received = received + (chunk and #chunk or 0)
        -- Never buffer a whole EPUB if a proxy/server ignores Range. Leave
        -- enough room for ordinary JSON authentication/error responses.
        if args.probe_hash and received > 4096 then return nil, "response_too_large" end
        if not chunk and not err then ended = true end
        return response_sink(chunk, err)
    end
    socketutil:set_timeout(args.timeout_block or socketutil.LARGE_BLOCK_TIMEOUT,
        args.timeout_total or socketutil.LARGE_TOTAL_TIMEOUT)
    local request = {
        url = url,
        method = args.method or "GET",
        headers = headers,
        redirect = false,
        sink = bounded_sink,
    }
    if body_json then
        request.source = ltn12.source.string(body_json)
    end

    self.log:info("http_request", {
        method = request.method,
        path = path,
        authenticated = authenticated,
    })

    local ok, completed, code, response_headers, status_line = pcall(function()
        return self:transportFor(url).request(request)
    end)
    socketutil:reset_timeout()

    if not ok then
        return { ok = false, kind = "network_error", status_line = tostring(completed) }
    end
    if isTimeoutCode(code) then
        return { ok = false, kind = "timeout", status_line = status_line }
    end
    if not completed or type(code) ~= "number" then
        return { ok = false, kind = "network_error", status_line = tostring(code) }
    end

    local raw_body = table.concat(sink)
    if args.probe_hash and code == 206 then
        local hash = Models.header(response_headers, "X-Storyteller-Hash")
        local range = Models.header(response_headers, "Content-Range")
        local size = type(range) == "string" and tonumber(range:match("^bytes 0%-0/(%d+)$"))
        if not ended or #raw_body ~= 1 or not size or size < 1
                or contentLength(response_headers) ~= 1
                or type(hash) ~= "string" or #hash ~= 64 or not hash:match("^%x+$") then
            return { ok = false, kind = "invalid_file_probe", status = code }
        end
        return { ok = true, kind = "success", status = code, hash = hash:lower(), size = size }
    end
    local data, decode_err = decodeJson(raw_body)
    if classifyAuthFailure(code, data) then
        return {
            ok = false,
            status = code,
            kind = "not_authenticated",
            data = data,
            raw_body = raw_body,
            headers = response_headers,
            status_line = status_line,
        }
    end

    if code == 403 then
        return { ok = false, status = code, kind = "permission_denied", data = data }
    end
    if args.probe_hash and SUCCESS_STATUSES[code] then
        return { ok = false, kind = "invalid_file_probe", status = code }
    end
    if data == nil and decode_err and raw_body ~= "" then
        return {
            ok = false,
            status = code,
            kind = "decode_error",
            raw_body = raw_body,
            headers = response_headers,
            status_line = status_line,
        }
    end
    if SUCCESS_STATUSES[code] then
        return {
            ok = true,
            status = code,
            kind = "success",
            data = data,
            raw_body = raw_body,
            headers = response_headers,
            status_line = status_line,
        }
    end

    if args.handled_statuses and args.handled_statuses[code] then
        return {
            ok = false,
            status = code,
            kind = "handled_error",
            data = data,
            raw_body = raw_body,
            headers = response_headers,
            status_line = status_line,
        }
    end

    return {
        ok = false,
        status = code,
        kind = "http_error",
        data = data,
        raw_body = raw_body,
        headers = response_headers,
        status_line = status_line,
    }
end

function Http:download(args)
    local Async = require("st_async")
    if Async:current() then
        return Async:await(function() return self:download(args) end, (args.timeout_total or 1800) + 15)
    end
    local url = self:makeUrl(args.path)
    if not url then
        return { ok = false, kind = "server_url_missing" }
    end

    local token = args.token or self.config:get("access_token")
    if type(token) ~= "string" or token == "" then
        return { ok = false, kind = "not_authenticated" }
    end

    local file, err = io.open(args.filepath, "wb")
    if not file then
        return { ok = false, kind = "network_error", status_line = err }
    end
    local function fail(result)
        pcall(function()
            file:close()
        end)
        os.remove(args.filepath)
        return result
    end

    local headers = {
        ["Accept"] = args.accept or "application/epub+zip,application/octet-stream",
        ["Accept-Encoding"] = "identity",
        ["Authorization"] = "Bearer " .. token,
    }
    socketutil:set_timeout(args.timeout_block or socketutil.FILE_BLOCK_TIMEOUT,
        args.timeout_total or 1800)
    local bytes = 0
    local digest = require("ffi/sha2").sha256()
    local started = os.time()
    local closed = false
    local function sink(chunk, sink_error)
        if sink_error then return nil, sink_error end
        if not chunk then
            if not file:flush() or not require("ffi/util").fsyncOpenedFile(file) then
                return nil, "download storage sync failed"
            end
            local close_ok, close_error = file:close()
            closed = true
            return close_ok and 1 or nil, close_error
        end
        if socketutil.total_timeout >= 0 and os.time() - started > socketutil.total_timeout then
            return nil, socketutil.SINK_TIMEOUT_CODE
        end
        local written, write_error = file:write(chunk)
        if not written then return nil, write_error end
        bytes = bytes + #chunk
        digest(chunk)
        return 1
    end
    local request = {
        url = url,
        method = "GET",
        headers = headers,
        redirect = false,
        sink = sink,
    }

    self.log:info("http_download", { path = args.path })

    local ok, completed, code, response_headers, status_line = pcall(function()
        return self:transportFor(url).request(request)
    end)
    socketutil:reset_timeout()

    if not ok then
        return fail{ ok = false, kind = "network_error", status_line = tostring(completed) }
    end
    if isTimeoutCode(code) then
        return fail{ ok = false, kind = "timeout", status_line = status_line }
    end
    if not completed or type(code) ~= "number" then
        return fail{ ok = false, kind = "network_error", status_line = tostring(code) }
    end
    if classifyAuthFailure(code) then
        return fail{
            ok = false,
            status = code,
            kind = "not_authenticated",
            headers = response_headers,
            status_line = status_line,
        }
    end
    if code == 403 then
        return fail{ ok = false, status = code, kind = "permission_denied" }
    end
    -- This is a full download: a 206 response is never safe to commit.
    if code == 200 then
        local ctype = contentType(response_headers)
        if ctype:match("^text/html") or ctype:find("application/json", 1, true) then
            return fail{
                ok = false,
                status = code,
                kind = "unexpected_content_type",
                headers = response_headers,
                status_line = status_line,
            }
        end
        local expected_length = contentLength(response_headers)
        if bytes == 0 then
            return fail{
                ok = false,
                status = code,
                kind = "empty_download",
                headers = response_headers,
                status_line = status_line,
            }
        end
        if not closed or (expected_length and bytes ~= expected_length) then
            return fail{ ok = false, status = code, kind = "incomplete_download" }
        end
        local expected_hash = Models.header(response_headers, "X-Storyteller-Hash")
        if type(expected_hash) ~= "string" or #expected_hash ~= 64
                or not expected_hash:match("^%x+$") or digest() ~= expected_hash:lower() then
            return fail{ ok = false, status = code, kind = "hash_mismatch" }
        end
        return {
            ok = true,
            status = code,
            kind = "success",
            headers = response_headers,
            status_line = status_line,
            downloaded_hash = Models.header(response_headers, "X-Storyteller-Hash"),
        }
    end
    return fail{
        ok = false,
        status = code,
        kind = "http_error",
        headers = response_headers,
        status_line = status_line,
    }
end

local MAX_IMAGE_BYTES = 4 * 1024 * 1024
local MAX_IMAGE_REDIRECTS = 3

local function origin(url)
    return type(url) == "string" and url:match("^(https?://[^/?#]+)") or nil
end

-- Cover images. Storyteller's /books/:id/cover answers with a redirect to its
-- image store, so follow up to three redirects, but only on the server's own
-- origin: the access token must never go to another host.
function Http:fetchImage(args)
    local Async = require("st_async")
    if Async:current() then
        return Async:await(function() return self:fetchImage(args) end, (args.timeout_total or 30) + 15)
    end
    local url = self:makeUrl(args.path)
    if not url then
        return { ok = false, kind = "server_url_missing" }
    end
    local token = args.token or self.config:get("access_token")
    if type(token) ~= "string" or token == "" then
        return { ok = false, kind = "not_authenticated" }
    end
    local server_origin = origin(url)
    local temporary = args.filepath .. ".storyteller-writing"
    for _ = 0, MAX_IMAGE_REDIRECTS do
        local file = io.open(temporary, "wb")
        if not file then
            return { ok = false, kind = "storage_error" }
        end
        local bytes = 0
        local function sink(chunk, sink_error)
            if sink_error then return nil, sink_error end
            if not chunk then return 1 end
            bytes = bytes + #chunk
            if bytes > MAX_IMAGE_BYTES then return nil, "image_too_large" end
            if not file:write(chunk) then return nil, "write_failed" end
            return 1
        end
        socketutil:set_timeout(args.timeout_block or 15,
            args.timeout_total or 30)
        local ok, completed, code, headers = pcall(function()
            return self:transportFor(url).request{
                url = url,
                method = "GET",
                headers = {
                    ["Accept"] = "image/jpeg,image/png,image/*;q=0.5",
                    ["Accept-Encoding"] = "identity",
                    ["Authorization"] = "Bearer " .. token,
                },
                redirect = false,
                sink = sink,
            }
        end)
        socketutil:reset_timeout()
        local closed = pcall(file.close, file)
        local function fail(result)
            os.remove(temporary)
            return result
        end
        if not ok or not completed or type(code) ~= "number" then
            return fail{ ok = false, kind = isTimeoutCode(code) and "timeout" or "network_error" }
        end
        if code == 301 or code == 302 or code == 303 or code == 307 or code == 308 then
            local location = Models.header(headers, "Location")
            if type(location) ~= "string" or location == "" then
                return fail{ ok = false, kind = "http_error", status = code }
            end
            if location:sub(1, 1) == "/" and location:sub(2, 2) ~= "/" then
                location = server_origin .. location
            end
            if origin(location) ~= server_origin then
                return fail{ ok = false, kind = "redirect_refused", status = code }
            end
            os.remove(temporary)
            url = location
        elseif code == 404 then
            return fail{ ok = false, kind = "no_image", status = code }
        elseif code ~= 200 then
            return fail{ ok = false, kind = classifyAuthFailure(code) and "not_authenticated" or "http_error", status = code }
        else
            local ctype = contentType(headers)
            if not closed or bytes == 0 or not ctype:match("^image/") then
                return fail{ ok = false, kind = "not_an_image", status = code }
            end
            if not os.rename(temporary, args.filepath) then
                return fail{ ok = false, kind = "storage_error" }
            end
            return { ok = true, kind = "success", status = code, bytes = bytes }
        end
    end
    return { ok = false, kind = "too_many_redirects" }
end

return Http
