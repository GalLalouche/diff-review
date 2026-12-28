local M = {}

local links = require("diff-review.links")
local SymbolKind = vim.lsp.protocol.SymbolKind

local function register_kind(name, id)
  SymbolKind[name] = id
  SymbolKind[id] = name
end

register_kind("Action", 27)
register_kind("Question", 28)
register_kind("Disagreement", 29)
register_kind("QuestionableDesign", 30)
register_kind("PossibleMistake", 31)
register_kind("MoreInformation", 32)
register_kind("Note", 33)

local TAGS = {
  { "QD", "QuestionableDesign", "^[Qq][Dd]%s*:?%s*(.*)$" },
  { "QD", "QuestionableDesign", "^[Qq]uestionable [Dd]esign%s*:?%s*(.*)$" },
  { "PM", "PossibleMistake", "^[Pp][Mm]%s*:?%s*(.*)$" },
  { "PM", "PossibleMistake", "^[Pp]ossible [Mm]istake%s*:?%s*(.*)$" },
  { "Q", "Question", "^[Qq]%s*:%s*(.*)$" },
  { "A", "Action", "^[Aa]ction%s*:?%s*(.*)$" },
  { "A", "Action", "^[Aa]%s*:%s*(.*)$" },
}

local function snippet(text, limit)
  text = text:gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
  if #text <= limit then
    return text
  end
  return text:sub(1, limit - 1) .. "…"
end

local function clean_path(raw)
  if not raw then
    return nil
  end
  local path = raw:gsub("\t.*$", "")
  if path == "/dev/null" then
    return nil
  end
  return path:gsub("^[ab]/", "")
end

local function classify_question(body)
  for _, spec in ipairs(TAGS) do
    local rest = body:match(spec[3])
    if rest then
      return spec[1], spec[2], rest
    end
  end
  return "Note", "Note", body
end

local function span(lines, start_lnum, end_lnum)
  return {
    start = { line = start_lnum - 1, character = 0 },
    ["end"] = { line = end_lnum - 1, character = #(lines[end_lnum] or "") },
  }
end

local function note_symbol(lines, note)
  local tag, kind_name, question = classify_question(note.question)
  local name
  local kind
  if note.reply == "ai" then
    name = "AI #" .. note.id
    kind = SymbolKind.Action
  elseif note.reply == "disagreement" then
    name = "D #" .. note.id
    kind = SymbolKind.Disagreement
  elseif note.reply == "info" then
    name = "More information needed"
    kind = SymbolKind.MoreInformation
    if question == "" then
      question = note.info or ""
    end
  else
    name = tag
    kind = SymbolKind[kind_name]
  end
  local text = snippet(question, 80)
  if text ~= "" then
    name = name .. ": " .. text
  end
  return {
    name = name,
    kind = kind,
    range = span(lines, note.start_lnum, note.end_lnum),
    selectionRange = span(lines, note.start_lnum, note.start_lnum),
  }
end

local function parse_note(lines, first, last)
  local questions = {}
  local reply, reply_id, info
  for lnum = first, last do
    local line = lines[lnum]
    if line:match("^#>>") then
      table.insert(questions, (line:gsub("^#>>%s*", "")))
    else
      local kind, value = links.note_reply(line)
      if kind == "info" then
        reply = kind
        info = value
      elseif kind and not reply then
        reply = kind
        reply_id = value
      end
    end
  end
  return {
    start_lnum = first,
    end_lnum = last,
    question = table.concat(questions, " "),
    reply = reply,
    id = reply_id,
    info = info,
  }
end

local function file_name(lines, lnum)
  local b = lines[lnum]:match("^diff %-%-git a/.+ b/(.+)$")
  if b then
    return clean_path(b) or b
  end
  local next_line = lines[lnum + 1]
  if lines[lnum]:match("^%-%-%- ") and next_line and next_line:match("^%+%+%+ ") then
    return clean_path(next_line:sub(5)) or clean_path(lines[lnum]:sub(5)) or "(diff)"
  end
  return "(diff)"
end

local function hunk_name(line)
  local sig = line:match("^@@ .+ @@%s*(.*)$")
  if sig and sig ~= "" then
    return sig
  end
  return line
end

local function hunk_kind(name)
  local lower = name:lower()
  local function word(text)
    return lower:find("%f[%w]" .. text .. "%f[%W]")
  end
  if word("interface") then
    return SymbolKind.Interface
  end
  if word("enum") then
    return SymbolKind.Enum
  end
  if word("struct") then
    return SymbolKind.Struct
  end
  if word("class") or word("record") then
    return SymbolKind.Class
  end
  if word("def") or name:find("%(") then
    return SymbolKind.Method
  end
  return SymbolKind.Function
end

function M.symbols(lines)
  local diff_end = links.diff_end(lines)
  local files = {}
  local cur_file
  local cur_hunk
  local lnum = 1
  while lnum <= diff_end do
    local line = lines[lnum]
    local is_git = line:match("^diff %-%-git ")
    local is_pair = line:match("^%-%-%- ") and lines[lnum + 1] and lines[lnum + 1]:match("^%+%+%+ ")
    if is_git or (is_pair and not (cur_file and cur_file.open_header)) then
      cur_file = {
        lnum = lnum,
        name = file_name(lines, lnum),
        open_header = true,
        hunks = {},
        notes = {},
      }
      cur_hunk = nil
      table.insert(files, cur_file)
      lnum = lnum + 1
    elseif line:match("^@@ .- @@") then
      if cur_file then
        cur_file.open_header = false
      else
        cur_file = { lnum = lnum, name = "(diff)", open_header = false, hunks = {}, notes = {} }
        table.insert(files, cur_file)
      end
      cur_hunk = { lnum = lnum, name = hunk_name(line), notes = {} }
      table.insert(cur_file.hunks, cur_hunk)
      lnum = lnum + 1
    elseif line:match("^#>>") then
      local last = lnum
      while last < diff_end and lines[last + 1]:match("^#>>") do
        last = last + 1
      end
      while last < diff_end and lines[last + 1]:match("^#<<") do
        last = last + 1
      end
      local note = parse_note(lines, lnum, last)
      if not cur_file then
        cur_file = { lnum = lnum, name = "(diff)", open_header = false, hunks = {}, notes = {} }
        table.insert(files, cur_file)
      end
      table.insert((cur_hunk or cur_file).notes, note)
      lnum = last + 1
    else
      lnum = lnum + 1
    end
  end

  local symbols = {}
  for index, file in ipairs(files) do
    local file_end = files[index + 1] and (files[index + 1].lnum - 1) or diff_end
    local children = {}
    for _, note in ipairs(file.notes) do
      table.insert(children, note_symbol(lines, note))
    end
    for hunk_index, hunk in ipairs(file.hunks) do
      if #hunk.notes > 0 then
        local next_hunk = file.hunks[hunk_index + 1]
        local hunk_end = next_hunk and (next_hunk.lnum - 1) or file_end
        local notes = {}
        for _, note in ipairs(hunk.notes) do
          table.insert(notes, note_symbol(lines, note))
        end
        table.insert(children, {
          name = hunk.name,
          kind = hunk_kind(hunk.name),
          range = span(lines, hunk.lnum, hunk_end),
          selectionRange = span(lines, hunk.lnum, hunk.lnum),
          children = notes,
        })
      end
    end
    if #children > 0 then
      table.insert(symbols, {
        name = file.name,
        kind = SymbolKind.File,
        range = span(lines, file.lnum, file_end),
        selectionRange = span(lines, file.lnum, file.lnum),
        children = children,
      })
    end
  end
  return symbols
end

local function flatten(symbols, uri, container, query, out)
  for _, symbol in ipairs(symbols) do
    if query == "" or symbol.name:lower():find(query, 1, true) then
      local item = {
        name = symbol.name,
        kind = symbol.kind,
        location = { uri = uri, range = symbol.selectionRange },
      }
      if container then
        item.containerName = container
      end
      table.insert(out, item)
    end
    if symbol.children then
      flatten(symbol.children, uri, symbol.name, query, out)
    end
  end
end

function M.workspace_symbols(query)
  query = (query or ""):lower()
  local out = {}
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) and vim.bo[buf].filetype == "diff" then
      local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
      flatten(M.symbols(lines), vim.uri_from_bufnr(buf), nil, query, out)
    end
  end
  return out
end

local function buf_for(uri)
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) and vim.uri_from_bufnr(buf) == uri then
      return buf
    end
  end
  local buf = vim.uri_to_bufnr(uri)
  if vim.api.nvim_buf_is_loaded(buf) then
    return buf
  end
  return nil
end

local function lines_for(uri)
  local buf = buf_for(uri)
  if not buf then
    return nil
  end
  return vim.api.nvim_buf_get_lines(buf, 0, -1, false), buf
end

local function block_text(lines, lnum)
  if not lines[lnum] then
    return nil
  end
  local first, last = links.note_bounds(lines, lnum)
  if not first then
    return lines[lnum]
  end
  local parts = {}
  for i = first, last do
    local body = lines[i]:gsub("^#>>%s*", ""):gsub("^#<<%s*", "")
    if body ~= "" then
      table.insert(parts, body)
    end
  end
  if #parts == 0 then
    return nil
  end
  return table.concat(parts, "\n")
end

local function definition_at(params)
  local lines, buf = lines_for(params.textDocument.uri)
  if not lines then
    return nil
  end
  local lnum = params.position.line + 1
  local target = links.counterpart(lines, lnum, params.position.character)
  if not target then
    return nil
  end
  return {
    uri = vim.uri_from_bufnr(buf),
    range = {
      start = { line = target.lnum - 1, character = target.col },
      ["end"] = { line = target.lnum - 1, character = target.end_col },
    },
  }
end

local function hover_at(params)
  local lines = lines_for(params.textDocument.uri)
  if not lines then
    return nil
  end
  local lnum = params.position.line + 1
  local target = links.counterpart(lines, lnum, params.position.character)
  local text
  if target then
    text = block_text(lines, target.lnum)
  else
    text = block_text(lines, lnum)
  end
  if not text or text == "" then
    return nil
  end
  return {
    contents = { kind = "plaintext", value = text },
  }
end

local function handle(method, params)
  if method == "initialize" then
    return nil, {
      capabilities = {
        positionEncoding = "utf-8",
        documentSymbolProvider = true,
        workspaceSymbolProvider = true,
        definitionProvider = true,
        hoverProvider = true,
      },
    }
  end
  if method == "shutdown" then
    return nil, nil
  end
  if method == "workspace/symbol" then
    return nil, M.workspace_symbols(params and params.query)
  end
  if method == "textDocument/documentSymbol" then
    local lines = lines_for(params.textDocument.uri)
    if not lines then
      return nil, {}
    end
    return nil, M.symbols(lines)
  end
  if method == "textDocument/definition" then
    return nil, definition_at(params)
  end
  if method == "textDocument/hover" then
    return nil, hover_at(params)
  end
  return nil, nil
end

local function server(dispatchers)
  local closing = false
  local next_id = 0
  return {
    request = function(method, params, callback, notify_reply)
      next_id = next_id + 1
      local message_id = next_id
      vim.schedule(function()
        if closing then
          return
        end
        local err, result = handle(method, params)
        callback(err, result)
        if notify_reply then
          notify_reply(message_id)
        end
      end)
      return true, message_id
    end,
    notify = function(method)
      if method == "exit" then
        closing = true
      end
      return true
    end,
    is_closing = function()
      return closing
    end,
    terminate = function()
      if not closing then
        closing = true
        dispatchers.on_exit(0, 0)
      end
    end,
  }
end

function M.attach(buf, symbol_key)
  if not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  vim.lsp.start({
    name = "diff-review",
    cmd = server,
    root_dir = vim.fn.getcwd(),
  }, {
    bufnr = buf,
    reuse_client = function(client, config)
      return client.name == config.name
    end,
  })
  if symbol_key and symbol_key ~= "" then
    vim.keymap.set("n", symbol_key, function()
      vim.lsp.buf.document_symbol()
    end, {
      buffer = buf,
      silent = true,
      desc = "List review notes",
    })
  end
end

function M.setup(opts)
  opts = opts or {}
  local symbol_key = "gO"
  if opts.keymaps and opts.keymaps.document_symbol ~= nil then
    symbol_key = opts.keymaps.document_symbol
  end

  local group = vim.api.nvim_create_augroup("DiffReviewOutline", { clear = true })
  vim.api.nvim_create_autocmd("FileType", {
    group = group,
    pattern = "diff",
    callback = function(args)
      M.attach(args.buf, symbol_key)
    end,
  })

  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) and vim.bo[buf].filetype == "diff" then
      M.attach(buf, symbol_key)
    end
  end
end

return M
