local M = {}

local ns = vim.api.nvim_create_namespace("diff_review_links")
local AI_REF = "AI%s*#%s*(%d+)"
-- "Disagreement #1" and "Disagreement: D #1"
local DIS_REF = "[Dd]isagreement%s*:?%s*[Dd]?%s*#%s*(%d+)"
-- "D #1" / "(D #1)", not the D inside the word Disagreement
local DIS_TAG = "%f[%w][Dd]%s*#%s*(%d+)"

local function setup_highlights()
  vim.api.nvim_set_hl(0, "DiffReviewLink", { link = "Underlined", default = true })
end

local function find_token_on_line(line, pattern, cursor_col)
  local first_match = nil
  local init = 1
  while init <= #line do
    local s, e, id = line:find(pattern, init)
    if not s then
      break
    end
    local match = {
      col = s - 1,
      end_col = e,
      id = tonumber(id),
    }
    if cursor_col and cursor_col >= match.col and cursor_col < match.end_col then
      return match, true
    end
    if not first_match then
      first_match = match
    end
    init = e + 1
  end
  return first_match, false
end

local function open_section(sections, name, start_lnum, body_lnum, total)
  for _, sec in pairs(sections) do
    if sec and sec.body_end == total then
      sec.body_end = start_lnum - 1
    end
  end
  sections[name] = { header_start = start_lnum, body_start = body_lnum, body_end = total }
end

local function parse_sections(lines)
  local sections = {
    action_items = nil,
    disagreements = nil,
  }
  for lnum, line in ipairs(lines) do
    local name = nil
    if line:match("^#%s*[Aa]ction [Ii]tems%s*#$") then
      name = "action_items"
    elseif line:match("^#%s*[Dd]isagreements%s*#$") then
      name = "disagreements"
    end
    if name then
      local start_lnum = (lnum > 1 and lines[lnum - 1]:match("^#+$")) and (lnum - 1) or lnum
      local body_lnum = (lines[lnum + 1] and lines[lnum + 1]:match("^#+$")) and (lnum + 2) or (lnum + 1)
      open_section(sections, name, start_lnum, body_lnum, #lines)
    end
  end
  return sections
end

local function get_diff_end(sections, total_lines)
  local diff_end = total_lines
  if sections.action_items then
    diff_end = math.min(diff_end, sections.action_items.header_start - 1)
  end
  if sections.disagreements then
    diff_end = math.min(diff_end, sections.disagreements.header_start - 1)
  end
  return diff_end
end

local function find_action_item_def(lines, sections, target_id)
  local sec = sections.action_items
  if not sec then
    return nil
  end
  for lnum = sec.body_start, sec.body_end do
    local s, e, id = lines[lnum]:find("^%s*(%d+)%.")
    if s and tonumber(id) == target_id then
      local num_s = lines[lnum]:find("%d", s)
      return { lnum = lnum, col = (num_s or s) - 1, end_col = e }
    end
  end
  return nil
end

local function dis_token(line)
  local s, e, id = line:find(DIS_REF)
  if not s then
    s, e, id = line:find(DIS_TAG)
  end
  if not s then
    s, e, id = line:find("^%s*(%d+)%.")
  end
  if not s then
    return nil
  end
  return tonumber(id), s, e
end

local function find_disagreement_def(lines, sections, target_id)
  local sec = sections.disagreements
  if not sec then
    return nil
  end
  for lnum = sec.body_start, sec.body_end do
    local id, s, e = dis_token(lines[lnum])
    if id == target_id then
      return { lnum = lnum, col = s - 1, end_col = e }
    end
  end
  return nil
end

local function find_inline_ref(lines, pattern, target_id)
  for lnum, line in ipairs(lines) do
    -- Inline replies are #<< lines. The summary repeats the same words, and a
    -- section header can sit above a later reply, so don't stop at diff_end.
    local note_at = line:find("#<<", 1, true)
    if note_at then
      local init = note_at
      while init <= #line do
        local s, e, id = line:find(pattern, init)
        if not s then
          break
        end
        if tonumber(id) == target_id then
          return { lnum = lnum, col = s - 1, end_col = e }
        end
        init = e + 1
      end
    end
  end
  return nil
end

local function current_section_entry(lines, sec, cursor_lnum, entry_pattern, alt_pattern)
  if not sec or cursor_lnum < sec.body_start or cursor_lnum > sec.body_end then
    return nil
  end
  if lines[cursor_lnum]:match("^%s*$") or lines[cursor_lnum]:match("^#+$") then
    return nil
  end
  for lnum = cursor_lnum, sec.body_start, -1 do
    local line = lines[lnum]
    if line:match("^%s*$") then
      break
    end
    local _, _, id = line:find(entry_pattern)
    if not id and alt_pattern then
      _, _, id = line:find(alt_pattern)
    end
    if id then
      return tonumber(id)
    end
  end
  return nil
end

local function note_line(line)
  return line:match("^#>>") or line:match("^#<<")
end

-- A note is one run of #>> lines plus the #<< reply under it. A later #>> is the next note.
function M.note_bounds(lines, lnum, limit)
  limit = limit or #lines
  if lnum < 1 or lnum > limit or not lines[lnum] or not note_line(lines[lnum]) then
    return nil
  end
  local first = lnum
  if lines[lnum]:match("^#<<") then
    while first > 1 and lines[first - 1]:match("^#<<") do
      first = first - 1
    end
    while first > 1 and lines[first - 1]:match("^#>>") do
      first = first - 1
    end
  else
    while first > 1 and lines[first - 1]:match("^#>>") do
      first = first - 1
    end
  end
  local last = first
  while last < limit and lines[last + 1] and lines[last + 1]:match("^#>>") do
    last = last + 1
  end
  while last < limit and lines[last + 1] and lines[last + 1]:match("^#<<") do
    last = last + 1
  end
  return first, last
end

local function dis_match_on_line(line, cursor_col)
  local match, exact = find_token_on_line(line, DIS_REF, cursor_col)
  if not match then
    match, exact = find_token_on_line(line, DIS_TAG, cursor_col)
  end
  return match, exact
end

local function find_ref_in_note_block(lines, diff_end, cursor_lnum, cursor_col)
  local line = lines[cursor_lnum]
  local ai_match, ai_exact = find_token_on_line(line, AI_REF, cursor_col)
  local dis_match, dis_exact = dis_match_on_line(line, cursor_col)

  if ai_exact then
    return "ai", ai_match.id
  end
  if dis_exact then
    return "disagreement", dis_match.id
  end
  if ai_match then
    return "ai", ai_match.id
  end
  if dis_match then
    return "disagreement", dis_match.id
  end

  if note_line(line) then
    local first, last = M.note_bounds(lines, cursor_lnum, diff_end)
    for lnum = first, last do
      local m_ai = find_token_on_line(lines[lnum], AI_REF)
      if m_ai then
        return "ai", m_ai.id
      end
      local m_dis = dis_match_on_line(lines[lnum])
      if m_dis then
        return "disagreement", m_dis.id
      end
    end
  end

  return nil, nil
end

local function jump_to(win, target)
  local top_line = vim.fn.line("w0", win)
  local bot_line = vim.fn.line("w$", win)
  vim.cmd("normal! m'")
  vim.api.nvim_win_set_cursor(win, { target.lnum, target.col })
  if target.lnum <= top_line + 2 or target.lnum >= bot_line then
    vim.cmd("normal! zz")
  end
end

local function collect_files(lines, diff_end)
  local files = {}
  local in_header = false
  for lnum = 1, diff_end do
    local line = lines[lnum]
    if line:match("^diff %-%-git ") then
      table.insert(files, { lnum = lnum, col = 0 })
      in_header = true
    elseif line:match("^%-%-%- ") and not in_header then
      if lines[lnum + 1] and lines[lnum + 1]:match("^%+%+%+ ") then
        table.insert(files, { lnum = lnum, col = 0 })
        in_header = true
      end
    elseif line:match("^@@ .- @@") then
      in_header = false
    end
  end
  return files
end

local function collect_inline_action_items(lines, diff_end)
  local items = {}
  for lnum = 1, diff_end do
    local s, e, id = lines[lnum]:find("AI%s*#(%d+)")
    if s then
      table.insert(items, { lnum = lnum, col = s - 1, end_col = e, id = tonumber(id) })
    end
  end
  return items
end

local function cycle_targets(targets, direction, empty_msg)
  if #targets == 0 then
    vim.notify("diff-review: " .. empty_msg, vim.log.levels.WARN)
    return
  end

  local win = vim.api.nvim_get_current_win()
  local cursor_lnum = vim.api.nvim_win_get_cursor(win)[1]
  local count = vim.v.count1
  local idx = nil

  if direction > 0 then
    for i, t in ipairs(targets) do
      if t.lnum > cursor_lnum then
        idx = i
        break
      end
    end
    idx = idx or 1
    idx = ((idx - 1 + (count - 1)) % #targets) + 1
  else
    for i = #targets, 1, -1 do
      if targets[i].lnum < cursor_lnum then
        idx = i
        break
      end
    end
    idx = idx or #targets
    idx = ((idx - 1 - (count - 1)) % #targets) + 1
  end

  jump_to(win, targets[idx])
end

function M.next_file()
  local buf = vim.api.nvim_get_current_buf()
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local diff_end = get_diff_end(parse_sections(lines), #lines)
  cycle_targets(collect_files(lines, diff_end), 1, "No files found in diff")
end

function M.prev_file()
  local buf = vim.api.nvim_get_current_buf()
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local diff_end = get_diff_end(parse_sections(lines), #lines)
  cycle_targets(collect_files(lines, diff_end), -1, "No files found in diff")
end

function M.next_action_item()
  local buf = vim.api.nvim_get_current_buf()
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local diff_end = get_diff_end(parse_sections(lines), #lines)
  cycle_targets(collect_inline_action_items(lines, diff_end), 1, "No action items found in diff")
end

function M.prev_action_item()
  local buf = vim.api.nvim_get_current_buf()
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local diff_end = get_diff_end(parse_sections(lines), #lines)
  cycle_targets(collect_inline_action_items(lines, diff_end), -1, "No action items found in diff")
end

local function disagreement_id_at(lines, sections, cursor_lnum)
  local dis_sec = sections.disagreements
  if not dis_sec or cursor_lnum < dis_sec.body_start or cursor_lnum > dis_sec.body_end then
    return nil
  end
  if lines[cursor_lnum]:match("^%s*$") or lines[cursor_lnum]:match("^#+$") then
    return nil
  end
  for lnum = cursor_lnum, dis_sec.body_start, -1 do
    if lines[lnum]:match("^%s*$") then
      break
    end
    local id = dis_token(lines[lnum])
    if id then
      return id
    end
  end
  return nil
end

-- The other end of an AI or disagreement link. The second return is the
-- warning to show when the note is recognized but its partner is missing.
local function counterpart(lines, cursor_lnum, cursor_col)
  local sections = parse_sections(lines)
  local diff_end = get_diff_end(sections, #lines)

  if cursor_lnum <= diff_end then
    local kind, id = find_ref_in_note_block(lines, diff_end, cursor_lnum, cursor_col)
    if kind == "ai" then
      return find_action_item_def(lines, sections, id), "Action item #" .. id .. " not found"
    elseif kind == "disagreement" then
      return find_disagreement_def(lines, sections, id), "Disagreement #" .. id .. " not found"
    end
    return nil, nil
  end

  local ai_id = current_section_entry(lines, sections.action_items, cursor_lnum, "^%s*(%d+)%.")
  if ai_id then
    return find_inline_ref(lines, AI_REF, ai_id), "Inline AI #" .. ai_id .. " not found"
  end

  local dis_id = disagreement_id_at(lines, sections, cursor_lnum)
  if dis_id then
    local target = find_inline_ref(lines, DIS_REF, dis_id) or find_inline_ref(lines, DIS_TAG, dis_id)
    return target, "Inline Disagreement #" .. dis_id .. " not found"
  end
  return nil, nil
end

function M.counterpart(lines, lnum, col)
  local target = counterpart(lines, lnum, col)
  return target
end

function M.diff_end(lines)
  return get_diff_end(parse_sections(lines), #lines)
end

function M.note_reply(line)
  if not line:find("#<<", 1, true) then
    return nil
  end
  local _, _, ai = line:find(AI_REF)
  if ai then
    return "ai", tonumber(ai)
  end
  local dis = dis_match_on_line(line)
  if dis then
    return "disagreement", dis.id
  end
  local info = line:match("^#<<%s*[Mm]ore information needed%s*:?%s*(.*)$")
  if info then
    return "info", info
  end
  return nil
end

function M.goto_link()
  local win = vim.api.nvim_get_current_win()
  local buf = vim.api.nvim_win_get_buf(win)
  local cursor = vim.api.nvim_win_get_cursor(win)
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local target, err = counterpart(lines, cursor[1], cursor[2])
  if target then
    jump_to(win, target)
    return
  end
  if err then
    vim.notify("diff-review: " .. err, vim.log.levels.WARN)
    return
  end

  vim.cmd("normal! gd")
end

function M.highlight_buf(buf)
  if not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)

  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local sections = parse_sections(lines)
  local diff_end = get_diff_end(sections, #lines)

  local function add_pattern_highlights(lnum, line, pattern)
    local init = 1
    while init <= #line do
      local s, e = line:find(pattern, init)
      if not s then
        break
      end
      vim.api.nvim_buf_set_extmark(buf, ns, lnum - 1, s - 1, {
        end_col = e,
        hl_group = "DiffReviewLink",
      })
      init = e + 1
    end
  end

  for lnum = 1, diff_end do
    local line = lines[lnum]
    add_pattern_highlights(lnum, line, "AI%s*#%s*%d+")
    add_pattern_highlights(lnum, line, "[Dd]isagreement%s*:?%s*[Dd]?%s*#%s*%d+")
  end

  if sections.action_items then
    for lnum = sections.action_items.body_start, sections.action_items.body_end do
      local line = lines[lnum]
      local s, e = line:find("^%s*%d+%.")
      if s then
        local num_s = line:find("%d", s) or s
        vim.api.nvim_buf_set_extmark(buf, ns, lnum - 1, num_s - 1, {
          end_col = e,
          hl_group = "DiffReviewLink",
        })
      end
    end
  end

  if sections.disagreements then
    for lnum = sections.disagreements.body_start, sections.disagreements.body_end do
      local line = lines[lnum]
      local s, e = line:find("[Dd]isagreement%s*:?%s*[Dd]?%s*#%s*%d+")
      if not s then
        s, e = line:find("%f[%w][Dd]%s*#%s*%d+")
      end
      if not s then
        s, e = line:find("^%s*%d+%.")
      end
      if s then
        local tok_s = line:find("%S", s) or s
        vim.api.nvim_buf_set_extmark(buf, ns, lnum - 1, tok_s - 1, {
          end_col = e,
          hl_group = "DiffReviewLink",
        })
      end
    end
  end
end

function M.attach(buf, keys)
  if not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  vim.keymap.set("n", keys.goto_link, M.goto_link, {
    buffer = buf,
    silent = true,
    desc = "Jump between inline AI/Disagreement and section entry",
  })
  vim.keymap.set("n", keys.next_file, M.next_file, {
    buffer = buf,
    silent = true,
    desc = "Jump to next file in diff",
  })
  vim.keymap.set("n", keys.prev_file, M.prev_file, {
    buffer = buf,
    silent = true,
    desc = "Jump to previous file in diff",
  })
  vim.keymap.set("n", keys.next_action_item, M.next_action_item, {
    buffer = buf,
    silent = true,
    desc = "Jump to next inline action item in diff",
  })
  vim.keymap.set("n", keys.prev_action_item, M.prev_action_item, {
    buffer = buf,
    silent = true,
    desc = "Jump to previous inline action item in diff",
  })
  M.highlight_buf(buf)
end

function M.setup(opts)
  opts = opts or {}
  local km = opts.keymaps or {}
  local keys = {
    goto_link = km.goto_link or "gd",
    next_file = km.next_file or "]f",
    prev_file = km.prev_file or "[f",
    next_action_item = km.next_action_item or "]a",
    prev_action_item = km.prev_action_item or "[a",
  }

  setup_highlights()

  local group = vim.api.nvim_create_augroup("DiffReviewLinks", { clear = true })

  vim.api.nvim_create_autocmd("ColorScheme", {
    group = group,
    callback = setup_highlights,
  })

  vim.api.nvim_create_autocmd("FileType", {
    group = group,
    pattern = "diff",
    callback = function(args)
      M.attach(args.buf, keys)
    end,
  })

  vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI", "BufEnter" }, {
    group = group,
    callback = function(args)
      if vim.api.nvim_buf_is_valid(args.buf) and vim.bo[args.buf].filetype == "diff" then
        M.highlight_buf(args.buf)
      end
    end,
  })

  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) and vim.bo[buf].filetype == "diff" then
      M.attach(buf, keys)
    end
  end
end

return M
