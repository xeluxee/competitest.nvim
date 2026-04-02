---Submit provider system for competitive programming judges
---@module "competitest.submit"
local utils = require("competitest.utils")
local M = {}

---@class competitest.SubmitOptions
---@field problem_id string? explicit problem ID (if not auto-detected)
---@field language string? explicit language (if not auto-detected from filetype)
---@field files string[]? list of file paths to submit (defaults to current buffer)
---@field mainclass string? mainclass for Java/Kotlin/Scala
---@field force boolean? skip confirmation prompt

---@class competitest.SubmissionResult
---@field success boolean whether submission was accepted by the server
---@field submission_id string? submission ID from the judge (if available)
---@field message string human-readable status message
---@field error string? error message if submission failed

---@class competitest.SubmissionStatus
---@field status_id integer numeric status code
---@field status_text string human-readable status
---@field test_cases_done integer? number of test cases completed
---@field test_cases_total integer? total number of test cases
---@field test_results string[]? array of test case results ("AC", "WA", "TLE", etc.)
---@field cpu_time string? execution time
---@field score string? score or percentage
---@field compile_error string? compilation error message if any
---@field done boolean whether judging is complete

---Submit provider interface
---All providers must implement this interface
---@class competitest.SubmitProvider
---@field name string provider name (e.g., "kattis", "codeforces")
---@field supports_multiple_files boolean whether this provider supports multi-file submissions
---@field setup fun(config: table): boolean, string? validate and store provider configuration
---@field can_submit fun(bufnr: integer, opts: competitest.SubmitOptions): boolean, string? check if this provider can handle the submission
---@field submit fun(bufnr: integer, opts: competitest.SubmitOptions, callback: fun(result: competitest.SubmissionResult)) perform the submission asynchronously
---@field submit_multiple fun(files: string[], opts: competitest.SubmitOptions, callback: fun(result: competitest.SubmissionResult))? perform multi-file submission asynchronously (optional)
---@field get_status fun(submission_id: string, callback: fun(status: competitest.SubmissionStatus?))? get status of a submission asynchronously (optional, for live tracking)

---Registry of all registered submit providers
---@type table<string, competitest.SubmitProvider>
M.providers = {}

---Register a submit provider
---@param provider competitest.SubmitProvider
function M.register_provider(provider)
	if not provider.name then
		error("Provider must have a name")
	end
	if M.providers[provider.name] then
		utils.notify("Submit provider '" .. provider.name .. "' is already registered", "WARN")
		return
	end

	-- Validate required methods
	local required = { "setup", "can_submit", "submit" }
	for _, method in ipairs(required) do
		if type(provider[method]) ~= "function" then
			error("Provider '" .. provider.name .. "' missing required method: " .. method)
		end
	end

	M.providers[provider.name] = provider
end

---Get a provider by name
---@param name string provider name
---@return competitest.SubmitProvider?
function M.get_provider(name)
	return M.providers[name]
end

---List all registered provider names
---@return string[]
function M.list_providers()
	local names = {}
	for name, _ in pairs(M.providers) do
		table.insert(names, name)
	end
	table.sort(names)
	return names
end

---Auto-load all providers that are explicitly enabled in user configuration
function M.load_providers()
	local config_mod = require("competitest.config")
	local submit_cfg = (config_mod.current_setup or {}).submit or {}

	-- Map provider config keys to module paths
	local provider_modules = {
		kattis = "competitest.submit.providers.kattis",
		-- codeforces = "competitest.submit.providers.codeforces",
		-- atcoder = "competitest.submit.providers.atcoder",
	}

	-- Only load and initialize providers that are explicitly enabled
	for provider_name, module_name in pairs(provider_modules) do
		local provider_cfg = submit_cfg[provider_name]
		-- Provider must be a table with enable = true
		if type(provider_cfg) == "table" and provider_cfg.enable == true then
			local ok, provider = pcall(require, module_name)
			if ok and provider then
				M.register_provider(provider)

				-- Call setup with the provider's config table
				local success, err = provider.setup(provider_cfg)
				if not success then
					utils.notify(
						"Provider '" .. provider_name .. "' setup failed: " .. (err or "unknown error"),
						"WARN"
					)
					-- Provider remains registered; user will see error when trying to use
				end
			else
				utils.notify("Failed to load provider module: " .. provider_name, "WARN")
			end
		end
	end
end

---Submit multiple files using the specified provider
---@param provider_name string? name of provider to use (if nil, will prompt user)
---@param files string[] list of file paths to submit
---@param opts competitest.SubmitOptions? submission options
---@return boolean success
function M.submit_multiple(provider_name, files, opts)
	opts = opts or {}

	-- If no provider specified, prompt user
	if not provider_name then
		local provider_names = M.list_providers()
		if #provider_names == 0 then
			utils.notify("No submit providers registered", "ERROR")
			return false
		end

		if #provider_names == 1 then
			provider_name = provider_names[1]
		else
			vim.ui.select(provider_names, {
				prompt = "Select submit provider:",
			}, function(choice)
				if choice then
					M.submit_multiple(choice, files, opts)
				end
			end)
			return true
		end
	end

	local provider = M.get_provider(provider_name)
	if not provider then
		utils.notify("Submit provider '" .. provider_name .. "' not found", "ERROR")
		return false
	end

	-- Check if provider supports multi-file submissions
	if not provider.supports_multiple_files then
		utils.notify("Provider '" .. provider_name .. "' does not support multi-file submissions", "ERROR")
		return false
	end

	if not provider.submit_multiple then
		utils.notify("Provider '" .. provider_name .. "' does not implement submit_multiple", "ERROR")
		return false
	end

	-- Show initial notification
	utils.notify("Submitting...", "INFO")

	-- Perform the submission asynchronously
	provider.submit_multiple(files, opts, function(result)
		if result.success then
			-- Build submission URL (provider-specific)
			local submission_url = nil
			if provider.name == "kattis" and result.submission_id then
				submission_url = string.format("https://open.kattis.com/submissions/%s", result.submission_id)
			end

			local msg = "Submitted successfully!"
			if submission_url then
				msg = msg .. " - View: " .. submission_url
			elseif result.submission_id then
				msg = msg .. " (ID: " .. result.submission_id .. ")"
			end
			utils.notify(msg, "INFO")

			-- If provider supports status tracking and we have a submission ID, start background polling
			if provider.get_status and result.submission_id then
				M.poll_submission_status(provider, result.submission_id)
			end
		else
			utils.notify("Submission failed: " .. result.message, "ERROR")
			if result.error then
				utils.notify(result.error, "ERROR")
			end
		end
	end)

	return true -- async operation started
end

---Submit a solution using the specified provider
---@param provider_name string? name of provider to use (if nil, will prompt user)
---@param bufnr integer buffer number to submit
---@param opts competitest.SubmitOptions? submission options
---@return boolean success
function M.submit(provider_name, bufnr, opts)
	opts = opts or {}

	-- If no provider specified, prompt user
	if not provider_name then
		local provider_names = M.list_providers()
		if #provider_names == 0 then
			utils.notify("No submit providers registered", "ERROR")
			return false
		end

		if #provider_names == 1 then
			-- Only one provider, use it
			provider_name = provider_names[1]
		else
			-- Multiple providers, ask user
			vim.ui.select(provider_names, {
				prompt = "Select submit provider:",
			}, function(choice)
				if choice then
					M.submit(choice, bufnr, opts)
				end
			end)
			return true -- async, actual result will come later
		end
	end

	local provider = M.get_provider(provider_name)
	if not provider then
		utils.notify("Submit provider '" .. provider_name .. "' not found", "ERROR")
		return false
	end

	-- Check if provider can handle this submission
	local can_submit, reason = provider.can_submit(bufnr, opts)
	if not can_submit then
		utils.notify("Cannot submit: " .. (reason or "unknown error"), "ERROR")
		return false
	end

	-- Show initial notification
	utils.notify("Submitting...", "INFO")

	-- Perform the submission asynchronously
	provider.submit(bufnr, opts, function(result)
		if result.success then
			-- Build submission URL (provider-specific)
			local submission_url = nil
			if provider.name == "kattis" and result.submission_id then
				submission_url = string.format("https://open.kattis.com/submissions/%s", result.submission_id)
			end

			local msg = "Submitted successfully!"
			if submission_url then
				msg = msg .. " - View: " .. submission_url
			elseif result.submission_id then
				msg = msg .. " (ID: " .. result.submission_id .. ")"
			end
			utils.notify(msg, "INFO")

			-- If provider supports status tracking and we have a submission ID, start background polling
			if provider.get_status and result.submission_id then
				M.poll_submission_status(provider, result.submission_id)
			end
		else
			utils.notify("Submission failed: " .. result.message, "ERROR")
			if result.error then
				utils.notify(result.error, "ERROR")
			end
		end
	end)

	return true -- async operation started
end

---Poll submission status in background and show final notification
---RELIABLE VERSION: Matches kattis-cli.py pattern with retry logic and fallback notifications
---@param provider competitest.SubmitProvider
---@param submission_id string
function M.poll_submission_status(provider, submission_id)
	local luv = vim.uv and vim.uv or vim.loop
	local poll_count = 0
	local max_polls = 240 -- 240 * 250ms = 60 seconds max
	local completed = false
	local consecutive_failures = 0
	local max_consecutive_failures = 5 -- Allow 5 transient failures before giving up

	-- Build submission URL for fallback notifications (provider-specific)
	local submission_url = nil
	if provider.name == "kattis" then
		submission_url = string.format("https://open.kattis.com/submissions/%s", submission_id)
	end

	local timer = luv.new_timer()
	local function poll()
		if completed then
			return
		end

		poll_count = poll_count + 1

		-- Timeout: ALWAYS show fallback notification (never leave user hanging)
		if poll_count > max_polls then
			completed = true
			if timer and not timer:is_closing() then
				timer:stop()
				timer:close()
			end
			if submission_url then
				utils.notify("Submission tracking timed out - View at: " .. submission_url, "WARN")
			else
				utils.notify("Submission tracking timed out", "WARN")
			end
			return
		end

		provider.get_status(submission_id, function(status)
			if completed then
				return
			end

			if not status then
				-- Failed to get status - increment failure counter (retry logic)
				consecutive_failures = consecutive_failures + 1

				-- Too many consecutive failures: ALWAYS show fallback notification
				if consecutive_failures >= max_consecutive_failures then
					completed = true
					vim.schedule(function()
						if timer and not timer:is_closing() then
							timer:stop()
							timer:close()
						end
						if submission_url then
							utils.notify("Failed to track submission - View at: " .. submission_url, "WARN")
						else
							utils.notify("Failed to track submission status", "WARN")
						end
					end)
				end
				-- Otherwise: retry on next poll (transient error tolerance)
				return
			end

			-- Success: reset failure counter
			consecutive_failures = 0

			-- Check if judging is complete
			if status.done then
				completed = true
				vim.schedule(function()
					if timer and not timer:is_closing() then
						timer:stop()
						timer:close()
					end

					-- Build final notification message
					local msg = status.status_text

					-- Add test case info for failures
					if not status.status_text:match("Accept") and status.test_cases_total and status.test_cases_total > 0 then
						local failed = status.test_cases_total - (status.test_cases_done or 0)
						if failed > 0 then
							msg = msg .. string.format(" (failed %d/%d test cases)", failed, status.test_cases_total)
						elseif status.test_cases_done and status.test_cases_done > 0 then
							msg = msg .. string.format(" (%d/%d test cases)", status.test_cases_done, status.test_cases_total)
						end
					end

					-- Choose notification level and icon based on result
					local level, icon
					if status.status_text:match("Accept") then
						level = "INFO"
						icon = ""
					else
						level = "ERROR"
						icon = ""
					end

					-- GUARANTEED third notification
					utils.notify(msg, level, icon)
				end)
			end
		end)
	end

	-- Poll every 250ms
	timer:start(250, 250, vim.schedule_wrap(poll))
end

-- Load all providers when module is first required
M.load_providers()

return M
