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
	local preselect_idx = nil
	for i, file in ipairs(files) do
		local basename = vim.fn.fnamemodify(file, ":t")
		table.insert(items, {
			text = basename,
			file = file,
		})
		if file == current_file then
			preselect_idx = i
		end
	end

	-- Use snacks.picker with minimal config, trust user's snacks configuration
	local result = snacks.picker.pick(items, {
		prompt = "Select files to submit",
		multi = true,
		current = preselect_idx,
	})

	-- Extract file paths from selected items
	if result and #result > 0 then
		local selected_files = {}
		for _, item in ipairs(result) do
			table.insert(selected_files, item.file)
		end
		callback(selected_files)
	else
		callback(nil)
	end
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

---Create a status window that can be updated progressively
---@param title string window title
---@return table status_window object with update() and close() methods
function M.create_status_window(title)
	local Popup = require("nui.popup")
	local config = require("competitest.config").get_global_config()

	local popup = Popup({
		enter = false,
		focusable = true,
		border = {
			style = config.floating_border or "rounded",
			text = {
				top = " " .. title .. " ",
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

	local timer = nil
	local closed = false

	-- Close handler
	local function close_window()
		if closed then return end
		closed = true
		if timer then
			timer:stop()
			timer:close()
			timer = nil
		end
		if popup.bufnr and api.nvim_buf_is_valid(popup.bufnr) then
			popup:unmount()
		end
	end

	-- Setup close keymaps
	popup:map("n", "q", close_window, { noremap = true })
	popup:map("n", "Q", close_window, { noremap = true })
	popup:map("n", "<Esc>", close_window, { noremap = true })

	return {
		popup = popup,
		timer = nil,
		closed = closed,
		---Update window content
		---@param lines string[] lines to display
		update = function(self, lines)
			if closed then return end
			vim.schedule(function()
				if popup.bufnr and api.nvim_buf_is_valid(popup.bufnr) then
					api.nvim_buf_set_lines(popup.bufnr, 0, -1, false, lines)
				end
			end)
		end,
		---Set timer for polling
		---@param timer_obj table vim.loop timer
		set_timer = function(self, timer_obj)
			self.timer = timer_obj
		end,
		---Close the window
		close = close_window,
		---Check if window is closed
		is_closed = function(self)
			return closed
		end,
	}
end

---Show submission status in a floating window with live updates
---@param provider competitest.SubmitProvider
---@param submission_id string
function M.show_submission_status(provider, submission_id)
	if not provider.get_status then
		utils.notify("Submission tracking not supported for " .. provider.name, "WARN")
		return
	end

	local status_win = M.create_status_window("Submission Status")

	-- Initial message
	status_win:update({
		"Submission ID: " .. submission_id,
		"Status: Checking status...",
		"",
		"⏳ Please wait..."
	})

	-- Poll submission status
	local timer = vim.loop.new_timer()
	status_win:set_timer(timer)

	local function update_status()
		if status_win:is_closed() then
			timer:stop()
			return
		end

		provider.get_status(submission_id, function(status)
			if status_win:is_closed() then
				timer:stop()
				return
			end

			if not status then
				status_win:close()
				utils.notify("Failed to get submission status", "ERROR")
				timer:stop()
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

			-- Update window
			status_win:update(lines)

			-- Stop polling if done
			if status.done then
				timer:stop()
				local cfg = require("competitest.config").get_global_config()
				if cfg.submit and cfg.submit.ui and cfg.submit.ui.auto_close_on_success then
					if status.status_text:match("Accept") then
						vim.defer_fn(function()
							status_win:close()
						end, 3000)
					end
				end
			end
		end)
	end

	-- Initial update
	update_status()

	-- Poll every 250ms
	timer:start(
		250,
		250,
		vim.schedule_wrap(function()
			update_status()
		end)
	)
end

return M
