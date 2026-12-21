-- ==============================================================================
-- tablas-listas.lua — Filtro de pandoc: convierte viñetas y listas en celdas de
--                      tablas en listas nativas (itemize/enumerate en LaTeX,
--                      ul/ol en HTML/EPUB) y respeta saltos <br> en celdas.
--
-- EL PROBLEMA
--   En tablas de Markdown (pipe tables), Obsidian y la mayoría de editores no
--   admiten saltos de línea con enter dentro de una celda sin romper la fila.
--   Por ello, tanto personas como asistentes de IA suelen escribir listas en
--   una sola línea usando viñetas unicode (•, ●, ○, ◦, ▪, ▫, ⁃), viñetas
--   Markdown (- ítem, * ítem) o listas numeradas (1. ítem, 2. ítem) separadas
--   por <br> o \newline.
--   Al compilar a PDF sin este filtro, LaTeX borra los <br> (pegando palabras)
--   o coloca todo en un solo párrafo horizontal sin formato de lista.
--
-- QUÉ HACE
--   Detecta automáticamente si una celda contiene una lista o saltos <br>:
--     1. Viñetas unicode (•, ●, ○, ◦, ▪, ▫, ⁃), separadas por espacios, <br>
--        o \newline -> pandoc.BulletList nativo (\begin{itemize} / <ul><li>).
--     2. Viñetas Markdown (- ítem o * ítem, al menos 2 ítems) separadas por
--        <br> o \newline -> pandoc.BulletList nativo.
--     3. Listas numeradas (1. / 2. o 1) / 2), secuenciales, al menos 2 ítems)
--        separadas por <br> o \newline -> pandoc.OrderedList nativo.
--     4. Si la celda contiene texto introductorio antes del primer ítem
--        (por ejemplo: "Requisitos:<br>• Punto 1<br>• Punto 2"), dicho texto
--        se preserva en un párrafo previo a la lista.
--     5. Si el punto medio se utiliza solo como separador tipográfico en una
--        misma línea continua (ej. "Inicio • Configuración • Perfil"), NO se
--        convierte en lista para evitar falsos positivos.
--     6. Saltos internos (<br> o \newline) dentro de un mismo ítem o en celdas
--        con <br> sin viñetas se convierten en saltos de línea limpios
--        (compatibles con LaTeX/PDF y EPUB/HTML). Celdas con fórmulas o con
--        \newline sin listas permanecen inalteradas.
--
-- CÓMO SE USA
--   Lo cargan defaults/estilo.yaml y defaults/epub.yaml.
--   No requiere ninguna sintaxis especial en los archivos Markdown: las tablas
--   estándar de Markdown se compilan de forma transparente y visualmente impecable.
-- ==============================================================================

local bullet_symbols = {
  ["•"] = true,
  ["●"] = true,
  ["○"] = true,
  ["◦"] = true,
  ["▪"] = true,
  ["▫"] = true,
  ["⁃"] = true,
}

local function check_bullet_prefix(s)
  if not s then return nil, nil end
  for b, _ in pairs(bullet_symbols) do
    if s == b then
      return b, ""
    elseif s:sub(1, #b) == b then
      return b, s:sub(#b + 1)
    end
  end
  return nil, nil
end

local function contains_any_bullet(inlines)
  for _, inline in ipairs(inlines) do
    if inline.tag == 'Str' then
      local b, _ = check_bullet_prefix(inline.text)
      if b then return true end
    end
  end
  return false
end

local function is_space(x)
  return x and (x.tag == 'Space' or x.tag == 'SoftBreak')
end

local function is_html_br(x)
  return x and x.tag == 'RawInline' and x.format == 'html'
    and x.text:match('^<[Bb][Rr]%s*/?>$') ~= nil
end

local function is_break(x)
  if not x then return false end
  if x.tag == 'LineBreak' then return true end
  if is_html_br(x) then return true end
  if x.tag == 'RawInline' and x.format == 'tex' and x.text:match('^\\newline') then
    return true
  end
  return false
end

local function trim_inlines(list)
  local i = 1
  while i <= #list and (is_space(list[i]) or is_break(list[i])) do
    i = i + 1
  end
  local j = #list
  while j >= i and (is_space(list[j]) or is_break(list[j])) do
    j = j - 1
  end
  local trimmed = {}
  for k = i, j do
    table.insert(trimmed, list[k])
  end
  return trimmed
end

local function trim_spaces(list)
  local i = 1
  while i <= #list and is_space(list[i]) do
    i = i + 1
  end
  local j = #list
  while j >= i and is_space(list[j]) do
    j = j - 1
  end
  local trimmed = {}
  for k = i, j do
    table.insert(trimmed, list[k])
  end
  return trimmed
end

local function had_break_before(leading_inlines)
  for i = #leading_inlines, 1, -1 do
    local x = leading_inlines[i]
    if is_break(x) then return true end
    if not is_space(x) then return false end
  end
  return false
end

local function split_segments(inlines)
  local segs = {}
  local cur = {}
  local has_break = false
  for _, x in ipairs(inlines) do
    if is_break(x) then
      has_break = true
      local t = trim_spaces(cur)
      if #t > 0 then table.insert(segs, t) end
      cur = {}
    else
      table.insert(cur, x)
    end
  end
  local t = trim_spaces(cur)
  if #t > 0 then table.insert(segs, t) end
  return segs, has_break
end

local function join_segments_with_breaks(segs)
  local out = {}
  for idx, seg in ipairs(segs) do
    if idx > 1 then
      table.insert(out, pandoc.LineBreak())
    end
    for _, x in ipairs(seg) do
      table.insert(out, x)
    end
  end
  return out
end

local function parse_md_bullet_segment(seg)
  if #seg < 3 then return nil, nil end
  local first = seg[1]
  if first.tag == 'Str' and (first.text == '-' or first.text == '*') and is_space(seg[2]) then
    local rest = {}
    for k = 3, #seg do table.insert(rest, seg[k]) end
    rest = trim_spaces(rest)
    if #rest > 0 then
      return first.text, rest
    end
  end
  return nil, nil
end

local function parse_ordered_segment(seg)
  if #seg < 3 then return nil, nil, nil end
  local first = seg[1]
  if first.tag == 'Str' and is_space(seg[2]) then
    local num_s, delim = first.text:match('^(%d+)([.)])$')
    if num_s then
      local num = tonumber(num_s)
      if num and num >= 1 and num <= 999 then
        local rest = {}
        for k = 3, #seg do table.insert(rest, seg[k]) end
        rest = trim_spaces(rest)
        if #rest > 0 then
          return num, delim, rest
        end
      end
    end
  end
  return nil, nil, nil
end

local function process_unicode_bullets(inlines)
  if not contains_any_bullet(inlines) then
    return nil
  end

  local leading_inlines = {}
  local items = {}
  local current_item = nil

  for _, inline in ipairs(inlines) do
    local is_bullet = false
    local rest_text = nil

    if inline.tag == 'Str' then
      local b, rest = check_bullet_prefix(inline.text)
      if b then
        is_bullet = true
        rest_text = rest
      end
    end

    if is_bullet then
      if current_item == nil then
        -- Primer bullet encontrado: verificar si había texto previo
        local trimmed_lead = trim_inlines(leading_inlines)
        if #trimmed_lead > 0 then
          if not had_break_before(leading_inlines) then
            -- Había texto previo en la misma línea sin salto: es separador inline (breadcrumb), no lista
            return nil
          end
        end
        leading_inlines = trimmed_lead
        current_item = {}
        if rest_text and #rest_text > 0 then
          table.insert(current_item, pandoc.Str(rest_text))
        end
      else
        -- Siguiente viñeta: guardar el ítem acumulado
        local trimmed = trim_inlines(current_item)
        if #trimmed > 0 then
          table.insert(items, { pandoc.Plain(trimmed) })
        end
        current_item = {}
        if rest_text and #rest_text > 0 then
          table.insert(current_item, pandoc.Str(rest_text))
        end
      end
    else
      if current_item == nil then
        table.insert(leading_inlines, inline)
      else
        if is_break(inline) then
          -- Limpiar espacios antes del salto y normalizar a LineBreak
          while #current_item > 0 and is_space(current_item[#current_item]) do
            table.remove(current_item, #current_item)
          end
          table.insert(current_item, pandoc.LineBreak())
        else
          if #current_item > 0 and current_item[#current_item].tag == 'LineBreak' and is_space(inline) then
            -- Omitir espacios redundantes inmediatamente después de un salto de línea
          else
            table.insert(current_item, inline)
          end
        end
      end
    end
  end

  if current_item ~= nil then
    local trimmed = trim_inlines(current_item)
    if #trimmed > 0 then
      table.insert(items, { pandoc.Plain(trimmed) })
    end
  end

  if #items == 0 then
    return nil
  end

  -- Normalizar <br> que puedan haber quedado en el texto introductorio
  local lead_clean = {}
  for _, x in ipairs(leading_inlines) do
    if is_html_br(x) then
      while #lead_clean > 0 and is_space(lead_clean[#lead_clean]) do
        table.remove(lead_clean, #lead_clean)
      end
      table.insert(lead_clean, pandoc.LineBreak())
    elseif not (#lead_clean > 0 and lead_clean[#lead_clean].tag == 'LineBreak' and is_space(x)) then
      table.insert(lead_clean, x)
    end
  end

  local result = {}
  if #lead_clean > 0 then
    table.insert(result, pandoc.Plain(lead_clean))
  end
  table.insert(result, pandoc.BulletList(items))

  if #result == 1 then
    return result[1]
  else
    return result
  end
end

local function process_break_lists(inlines)
  local segs, has_break = split_segments(inlines)
  if not has_break or #segs < 2 then
    return nil
  end

  -- 1. Intentar lista con viñetas Markdown (- ítem o * ítem, mínimo 2 ítems)
  local first_b_idx, marker = nil, nil
  for i, seg in ipairs(segs) do
    local m, _ = parse_md_bullet_segment(seg)
    if m then
      first_b_idx = i
      marker = m
      break
    end
  end
  if first_b_idx then
    local lead_segs = {}
    for i = 1, first_b_idx - 1 do table.insert(lead_segs, segs[i]) end
    local items = {}
    local cur = nil
    for i = first_b_idx, #segs do
      local m, content = parse_md_bullet_segment(segs[i])
      if m == marker then
        if cur then table.insert(items, { pandoc.Plain(cur) }) end
        cur = content
      elseif cur then
        table.insert(cur, pandoc.LineBreak())
        for _, x in ipairs(segs[i]) do table.insert(cur, x) end
      end
    end
    if cur then table.insert(items, { pandoc.Plain(cur) }) end
    if #items >= 2 then
      local result = {}
      if #lead_segs > 0 then
        table.insert(result, pandoc.Plain(join_segments_with_breaks(lead_segs)))
      end
      table.insert(result, pandoc.BulletList(items))
      return #result == 1 and result[1] or result
    end
  end

  -- 2. Intentar lista numerada secuencial (1. / 2. o 1) / 2), mínimo 2 ítems)
  local first_o_idx, start_num, delim = nil, nil, nil
  for i, seg in ipairs(segs) do
    local n, d, _ = parse_ordered_segment(seg)
    if n and n <= 99 then
      first_o_idx = i
      start_num = n
      delim = d
      break
    end
  end
  if first_o_idx then
    local lead_segs = {}
    for i = 1, first_o_idx - 1 do table.insert(lead_segs, segs[i]) end
    local items = {}
    local cur = nil
    local expected = start_num
    for i = first_o_idx, #segs do
      local n, d, content = parse_ordered_segment(segs[i])
      if n == expected and d == delim then
        if cur then table.insert(items, { pandoc.Plain(cur) }) end
        cur = content
        expected = expected + 1
      elseif cur then
        table.insert(cur, pandoc.LineBreak())
        for _, x in ipairs(segs[i]) do table.insert(cur, x) end
      end
    end
    if cur then table.insert(items, { pandoc.Plain(cur) }) end
    if #items >= 2 then
      local style = (delim == ')') and 'OneParen' or 'Period'
      local attrs = pandoc.ListAttributes(start_num, 'Decimal', style)
      local result = {}
      if #lead_segs > 0 then
        table.insert(result, pandoc.Plain(join_segments_with_breaks(lead_segs)))
      end
      table.insert(result, pandoc.OrderedList(items, attrs))
      return #result == 1 and result[1] or result
    end
  end

  return nil
end

local function replace_html_brs(inlines, block_ctor)
  local has_br = false
  for _, x in ipairs(inlines) do
    if is_html_br(x) then has_br = true; break end
  end
  if not has_br then return nil end

  local out = {}
  for _, x in ipairs(inlines) do
    if is_html_br(x) then
      while #out > 0 and is_space(out[#out]) do
        table.remove(out, #out)
      end
      if #out > 0 then
        table.insert(out, pandoc.LineBreak())
      end
    elseif not (#out > 0 and out[#out].tag == 'LineBreak' and is_space(x)) then
      table.insert(out, x)
    end
  end
  -- Quitar un salto sobrante al final
  while #out > 0 and (is_space(out[#out]) or out[#out].tag == 'LineBreak') do
    table.remove(out, #out)
  end
  return block_ctor(out)
end

local function process_inlines(inlines, block_ctor)
  local res = process_unicode_bullets(inlines)
  if res then return res end
  res = process_break_lists(inlines)
  if res then return res end
  return replace_html_brs(inlines, block_ctor)
end

function Table(tbl)
  return pandoc.walk_block(tbl, {
    Plain = function(p) return process_inlines(p.content, pandoc.Plain) end,
    Para = function(p) return process_inlines(p.content, pandoc.Para) end
  })
end
