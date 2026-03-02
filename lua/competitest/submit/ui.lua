---UI components for submission system
---@module "competitest.submit.ui"
local api = vim.api
local utils = require("competitest.utils")
local M = {}

---Show multi-select file picker for choosing files to submit
---@param current_bufnr integer current buffer number
---@param callback fun(files: string[]?) called with selected files or nil if cancelled
function M.show_file_picker(current_bufnr, callback)
	local current_file = api.nvim_buf_get_name(current_bufnr)
	local current_dir = vim.fn.fnamemodify(current_file, ":h")
	local current_ext = vim.fn.fnamemodify(current_file, ":e")

	-- Find all files with same extension in current directory
	local files = vim.fn.glob(current_dir .. "/*." .. current_ext, false, true)
	if #files == 0 then
		utils.notify("No files found in directory with extension ." .. current_ext, "WARN")
		callback(nil)
		return
	end

	-- Try snacks.nvim first (if available), fallback to nui.nvim
	local ok_snacks, snacks = pcall(require, "snacks")
	if ok_snacks and snacks.picker then
		M.show_file_picker_snacks(files, current_file, callback)
	else
		M.show_file_picker_nui(files, current_file, callback)
	end
end

---Multi-select picker using snacks.nvim
---@param files string[] list of file paths
---@param current_file string current buffer file path
---@param callback fun(files: string[]?)
function M.show_file_picker_snacks(files, current_file, callback)
	local snacks = require("snacks")

	-- Build items for picker
	local items = {}
	for i, file in ipairs(files) do
		local basename = vim.fn.fnamemodify(file, ":t")
		table.insert(items, {
			idx = i,
			score = i,
			text = basename,
			file = file,
		})
	end

	-- Use snacks.picker with custom items
	snacks.picker({
		title = "Select files to submit",
		items = items,
		format = function(item)
			return { { item.text } }
		end,
		confirm = function(picker, item)
			if item and item.file then
				callback({ item.file })
			else
				callback(nil)
			end
		end,
	})
end

---Multi-select picker using nui.nvim (fallback)
---@param files string[] list of file paths
---@param current_file string current buffer file path
---@param callback fun(files: string[]?)
function M.show_file_picker_nui(files, current_file, callback)
	local Menu = require("nui.menu")
	local event = require("nui.utils.autocmd").event

	-- Track selected files
	local selected = {}
	for _, file in ipairs(files) do
		selected[file] = (file == current_file) -- pre-select current buffer
	end

	local function get_menu_items()
		local items = {}
		for _, file in ipairs(files) do
			local basename = vim.fn.fnamemodify(file, ":t")
			local prefix = selected[file] and "[x] " or "[ ] "
			table.insert(items, Menu.item(prefix .. basename, { file = file }))
		end
		return items
	end

	local config = require("competitest.config").get_global_config()
	local menu = Menu({
		position = "50%",
		size = {
			width = 60,
			height = math.min(#files + 2, 20),
		},
		border = {
			style = config.floating_border or "rounded",
			text = {
				top = " Select Files (Space: toggle, Enter: submit) ",
				top_align = "center",
			},
		},
		win_options = {
			winhighlight = "Normal:Normal,FloatBorder:" .. (config.floating_border_highlight or "FloatBorder"),
		},
	}, {
		lines = get_menu_items(),
		keymap = {
			focus_next = { "j", "<Down>", "<Tab>" },
			focus_prev = { "k", "<Up>", "<S-Tab>" },
			close = { "<Esc>", "q", "Q" },
			submit = { "<CR>" },
		},
		on_submit = function()
			local selected_files = {}
			for file, is_selected in pairs(selected) do
				if is_selected then
					table.insert(selected_files, file)
				end
			end
			menu:unmount()
			if #selected_files > 0 then
				callback(selected_files)
			else
				utils.notify("No files selected", "WARN")
				callback(nil)
			end
		end,
	})

	-- Add space key to toggle selection
	menu:map("n", "<Space>", function()
		local current_line = api.nvim_win_get_cursor(menu.winid)[1]
		local file = files[current_line]
		if file then
			selected[file] = not selected[file]
			-- Refresh menu display
			menu:unmount()
			menu = Menu({
				position = "50%",
				size = {
					width = 60,
					height = math.min(#files + 2, 20),
				},
				border = {
					style = config.floating_border or "rounded",
					text = {
						top = " Select Files (Space: toggle, Enter: submit) ",
						top_align = "center",
					},
				},
			}, {
				lines = get_menu_items(),
				on_submit = function()
					local selected_files = {}
					for f, is_selected in pairs(selected) do
						if is_selected then
							table.insert(selected_files, f)
						end
					end
					menu:unmount()
					if #selected_files > 0 then
						callback(selected_files)
					else
						callback(nil)
					end
				end,
			})
			menu:mount()
			api.nvim_win_set_cursor(menu.winid, { current_line, 0 })
		end
	end, {})

	menu:mount()
end

---StatusWindow class for async submission progress tracking
---@class competitest.StatusWindow
---@field popup table nui.popup instance
---@field timer uv.uv_timer_t? polling timer
---@field submission_id string? submission ID being tracked
local StatusWindow = {}
StatusWindow.__index = StatusWindow

---Create a new StatusWindow
---@return competitest.StatusWindow
function StatusWindow:new()
	local Popup = require("nui.popup")
	local config = require("competitest.config").get_global_config()

	local popup = Popup({
		enter = false,
		focusable = true,
		border = {
			style = config.floating_border or "rounded",
			text = {
				top = " Submission Status ",
				top_align = "center",
			},
		},
		position = "50%",
		size = {
			width = 70,
			height = 10,
		},
		win_options = {
			winhighlight = "Normal:Normal,FloatBorder:" .. (config.floating_border_highlight or "FloatBorder"),
		},
	})

	popup:mount()

	local self = setmetatable({
		popup = popup,
		timer = nil,
		submission_id = nil,
	}, StatusWindow)

	-- Close on q, Q or <Esc>
	popup:map("n", "q", function()
		self:close()
	end, { noremap = true })
	popup:map("n", "Q", function()
		self:close()
	end, { noremap = true })
	popup:map("n", "<Esc>", function()
		self:close()
	end, { noremap = true })

	return self
end

---Update window content with message or status
---@param content string|string[] message or lines to display
function StatusWindow:update(content)
	vim.schedule(function()
		if not self.popup.bufnr or not api.nvim_buf_is_valid(self.popup.bufnr) then
			return
		end

		local lines = type(content) == "string" and { content } or content
		api.nvim_buf_set_lines(self.popup.bufnr, 0, -1, false, lines)
	end)
end

---Set submission ID being tracked
---@param submission_id string
function StatusWindow:set_submission_id(submission_id)
	self.submission_id = submission_id
end

---Close the status window and cleanup resources
function StatusWindow:close()
	if self.timer and not self.timer:is_closing() then
		self.timer:stop()
		self.timer:close()
		self.timer = nil
	end
	if self.popup then
		self.popup:unmount()
	end
end

---Show a submission progress window immediately (async)
---@return competitest.StatusWindow
function M.show_submission_progress()
	return StatusWindow:new()
end

---Start polling submission status asynchronously
---@param provider competitest.SubmitProvider
---@param submission_id string
---@param status_win competitest.StatusWindow
function M.start_status_polling(provider, submission_id, status_win)
	if not provider.get_status then
		utils.notify("Submission tracking not supported for " .. provider.name, "WARN")
		status_win:close()
		return
	end

	local luv = vim.uv and vim.uv or vim.loop
	local config = require("competitest.config").get_global_config()

	local function update_status()
		provider.get_status(submission_id, function(status)
			if not status then
				vim.schedule(function()
					utils.notify("Failed to get submission status", "ERROR")
					if status_win.timer and not status_win.timer:is_closing() then
						status_win.timer:stop()
						status_win.timer:close()
						status_win.timer = nil
					end
					if status_win.popup then
						status_win.popup:unmount()
					end
				end)
				return
			end

			-- Build status display
			local lines = {
				"Submission ID: " .. submission_id,
				"Status: " .. status.status_text,
				"",
			}

			if status.test_cases_total and status.test_cases_total > 0 then
				local progress = ""
				if status.test_results then
					for _, result in ipairs(status.test_results) do
						if result == "AC" or result == "Accepted" then
							progress = progress .. "."
						elseif result == "WA" or result == "Wrong Answer" then
							progress = progress .. "x"
						elseif result == "TLE" or result == "Time Limit Exceeded" then
							progress = progress .. "T"
						elseif result == "Running" then
							progress = progress .. "?"
						else
							progress = progress .. "-"
						end
					end
				end
				table.insert(lines, string.format("Test cases: [%s] %d / %d", progress, status.test_cases_done or 0, status.test_cases_total))
			end

			if status.cpu_time then
				table.insert(lines, "Time: " .. status.cpu_time)
			end

			if status.score then
				table.insert(lines, "Score: " .. status.score)
			end

			if status.compile_error then
				table.insert(lines, "")
				table.insert(lines, "Compilation Error:")
				for err_line in status.compile_error:gmatch("[^\r\n]+") do
					table.insert(lines, "  " .. err_line)
				end
			end

			-- Update popup content
			vim.schedule(function()
				if not status_win.popup.bufnr or not api.nvim_buf_is_valid(status_win.popup.bufnr) then
					if status_win.timer and not status_win.timer:is_closing() then
						status_win.timer:stop()
						status_win.timer:close()
						status_win.timer = nil
					end
					return
				end

				api.nvim_buf_set_lines(status_win.popup.bufnr, 0, -1, false, lines)

				-- Apply syntax highlighting
				local ns_id = api.nvim_create_namespace("competitest_submit")
				api.nvim_buf_clear_namespace(status_win.popup.bufnr, ns_id, 0, -1)

				-- Highlight status line based on result
				if status.done then
					local hl_group = status.status_text:match("Accept") and "CompetiTestCorrect" or "CompetiTestWrong"
					api.nvim_buf_add_highlight(status_win.popup.bufnr, ns_id, hl_group, 1, 0, -1)
				else
					api.nvim_buf_add_highlight(status_win.popup.bufnr, ns_id, "CompetiTestRunning", 1, 0, -1)
				end

				-- Stop polling if done
				if status.done then
					if status_win.timer and not status_win.timer:is_closing() then
						status_win.timer:stop()
						status_win.timer:close()
						status_win.timer = nil
					end
					if config.submit and config.submit.ui and config.submit.ui.auto_close_on_success then
						if status.status_text:match("Accept") then
							vim.defer_fn(function()
								status_win:close()
							end, 3000)
						end
					end
				end
			end)
		end)
	end

	-- Start polling every 250ms
	local timer = luv.new_timer()
	status_win.timer = timer

	-- Initial update immediately
	update_status()

	-- Then poll every 250ms
	timer:start(250, 250, vim.schedule_wrap(function()
		update_status()
	end))
end

return M
