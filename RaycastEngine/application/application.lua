-- PlotFlow - 可视化节点流程图编辑器
-- 核心入口：被 main.lua 通过 require("application.application") 加载

local imgui = Engine.ImGUI
local rl = Engine.Raylib
local sdl = Engine.SDL
local util = Engine.Util
local json = Engine.JSON

-- ========================================================
-- 基础工具模块
-- ========================================================
local Toolkit = {}

function Toolkit.clamp(v, min_v, max_v)
    return math.max(min_v, math.min(max_v, v))
end

function Toolkit.round(v)
    return math.floor(v + 0.5)
end

function Toolkit.snap_grid(v, grid)
    grid = grid or 20
    return math.floor(v / grid + 0.5) * grid
end

function Toolkit.snap_point(pt, grid)
    return {x = Toolkit.snap_grid(pt.x, grid), y = Toolkit.snap_grid(pt.y, grid)}
end

function Toolkit.read_text(path)
    local buffer, err = util.ReadAllTextUtf8(path)
    if not buffer then return nil, err end
    local text = buffer:get()
    util.UnloadFileBuffer(buffer)
    return text
end

function Toolkit.write_text(path, text)
    return util.WriteAllTextUtf8(path, text)
end

function Toolkit.file_exists(path)
    return util.FileExistsUtf8(path)
end

function Toolkit.deep_copy(value, seen)
    if type(value) ~= "table" then return value end
    seen = seen or {}
    if seen[value] then return seen[value] end
    local copy = {}
    seen[value] = copy
    for k, v in pairs(value) do
        copy[Toolkit.deep_copy(k, seen)] = Toolkit.deep_copy(v, seen)
    end
    return copy
end

function Toolkit.json_encode(t)
    local ok, result = pcall(function() return json.PrintFromLua(t) end)
    if ok then return result end
    return nil
end

function Toolkit.json_decode(str)
    local ok, result = pcall(function()
        local t = json.ParseToLua(str)
        return t
    end)
    if ok then return result end
    return nil
end

function Toolkit.im_vec(x, y)
    return imgui.ImVec2(x, y)
end

function Toolkit.im_color4(r, g, b, a)
    return {r = r, g = g, b = b, a = a or 255}
end

function Toolkit.color_get_u32(c)
    return bit.bor(bit.bor(bit.bor(bit.band(c.r, 0xFF), bit.lshift(bit.band(c.g, 0xFF), 8)),
        bit.lshift(bit.band(c.b, 0xFF), 16)), bit.lshift(bit.band(c.a or 255, 0xFF), 24))
end

function Toolkit.get_mouse_canvas(editor)
    if not editor or not editor.context then return {x = 0, y = 0} end
    local prev = imgui.NodeEditor.GetCurrentEditor()
    imgui.NodeEditor.SetCurrentEditor(editor.context)
    local screen = imgui.GetMousePos()
    local p = imgui.NodeEditor.ScreenToCanvas(screen)
    imgui.NodeEditor.SetCurrentEditor(prev)
    return {x = p.x, y = p.y}
end

-- ========================================================
-- 简易日志面板（底部控制台）
-- ========================================================
PlotFlowLog = {
    entries = {},
    max_entries = 500,
}

function PlotFlowLog.push(msg, level, extra)
    level = level or "info"
    local entry = {
        msg = tostring(msg),
        level = level,
        time = os.date("[%H:%M:%S]"),
        extra = extra,
        node_id = extra and extra.node_id,
    }
    table.insert(PlotFlowLog.entries, entry)
    while #PlotFlowLog.entries > PlotFlowLog.max_entries do
        table.remove(PlotFlowLog.entries, 1)
    end
end

function PlotFlowLog.info(msg) PlotFlowLog.push(msg, "info") end
function PlotFlowLog.warn(msg) PlotFlowLog.push(msg, "warning") end
function PlotFlowLog.error(msg) PlotFlowLog.push(msg, "error") end
function PlotFlowLog.success(msg) PlotFlowLog.push(msg, "success") end
function PlotFlowLog.clear() PlotFlowLog.entries = {} end

-- ========================================================
-- 节点类型注册中心 (中心的中心
-- ========================================================
PlotFlowNodeTypes = {}
local _node_defs = {}
local _node_categories = {}

-- type_id, def = {
--   name, description, icon, category, order, color,
--   build_inputs(builder, data),
--   build_outputs(builder, data),
--   default_data() -> table,
--   on_render(node, editor),
--   on_tick(node, editor),
-- }

function PlotFlowNodeTypes.register(def)
    assert(def and def.type_id, "node definition missing type_id")
    def.category = def.category or "通用"
    def.order = def.order or 999
    def.color = def.color or Toolkit.im_color4(120, 120, 120, 255)
    def.icon = def.icon or "file-paper-2-line"
    _node_defs[def.type_id] = def
    local cat_list = _node_categories[def.category]
    if not cat_list then
        cat_list = {}
        _node_categories[def.category] = cat_list
    end
    table.insert(cat_list, def)
end

function PlotFlowNodeTypes.get(type_id)
    return _node_defs[type_id]
end

function PlotFlowNodeTypes.list_categories()
    local list = {}
    for name, defs in pairs(_node_categories) do
        table.insert(list, {name = name, defs = defs})
    end
    table.sort(list, function(a, b)
        local ord_a = (a.defs and a.defs[1] and a.defs[1].order) or 999
        local ord_b = (b.defs and b.defs[1] and b.defs[1].order) or 999
        return ord_a < ord_b
    end)
    return list
end

-- ========================================================
-- 全局变量系统
-- ========================================================
PlotFlowVars = {
    list = {},
    name_index = {},
}

function PlotFlowVars.clear()
    PlotFlowVars.list = {}
    PlotFlowVars.name_index = {}
end

function PlotFlowVars.add(var)
    if not var or not var.name then return nil end
    -- 去重：同名追加数字
    local name = var.name
    local base = name
    local n = 1
    while PlotFlowVars.name_index[name] do
        name = base .. "_" .. tostring(n)
        n = n + 1
    end
    var.name = name
    var.type = var.type or "number"
    if var.value == nil then
        if var.type == "number" then var.value = 0
        elseif var.type == "bool" then var.value = false
        elseif var.type == "string" then var.value = ""
        else var.value = 0 end
    end
    var.description = var.description or ""
    table.insert(PlotFlowVars.list, var)
    PlotFlowVars.name_index[var.name] = var
    return var
end

function PlotFlowVars.remove(idx)
    local var = PlotFlowVars.list[idx]
    if not var then return end
    PlotFlowVars.name_index[var.name] = nil
    table.remove(PlotFlowVars.list, idx)
end

function PlotFlowVars.get(name)
    return PlotFlowVars.name_index[name]
end

function PlotFlowVars.set(name, value)
    local v = PlotFlowVars.get(name)
    if v then v.value = value end
end

function PlotFlowVars.eval_condition(expr)
    -- 简易条件表达式解析: 将 "变量名 运算符 值"
    -- 支持：== != > >= < <= && || ! ( ) number
    if not expr or expr == "" then return true, nil end
    local ok, result = pcall(function()
        local lua_code = expr
        -- 替换变量名
        for _, v in ipairs(PlotFlowVars.list) do
            lua_code = string.gsub(lua_code, "%f[%w_]" .. v.name .. "%f[^%w_]", function()
                if v.type == "string" then
                    return string.format("%q", tostring(v.value))
                elseif v.type == "bool" then
                    return v.value and "true" or "false"
                else
                    return tostring(v.value or 0)
                end
            end)
        end
        -- 替换逻辑符号
        lua_code = string.gsub(lua_code, "&&", "and")
        lua_code = string.gsub(lua_code, "||", "or")
        lua_code = string.gsub(lua_code, "!", "not ")
        lua_code = string.gsub(lua_code, "==", "==")
        local f, err = load("return (" .. lua_code .. ")")
        if not f then return false, err end
        local r = f()
        return r == true or (type(r) == "number" and r ~= 0)
    end)
    if not ok then return false, tostring(result) end
    return result == true or (type(result) == "number" and result ~= 0)
end

-- ========================================================
-- 编辑器状态
-- ========================================================
PlotFlowEditor = {
    context = nil,
    nodes = {},  -- [id] = {id, type_id, position, title, data, input_pins, output_pins, collapsed}
    edges = {},  -- [id] = {id, source, source_pin, target, target_pin, condition}
    groups = {},  -- 分组框
    max_uid = 0,
    selected_node = nil,
    selected_edge = nil,
    current_path = nil,
    project_name = "未命名项目",
    project_id = nil,
    is_dark = true,
    show_grid = true,
    grid_size = 20,
    autosave = true,
    zoom = 1.0,
    pan = {x = 0, y = 0},
    dirty = false,
    -- 模拟状态
    simulation = {
        active = false,
        current_node = nil,
        visited = {},
        stack = {},
        snapshot = nil,
        paused = true,
    },
    -- 视口
    -- 撤销/重做
    undo_stack = {},
    redo_stack = {},
}

function PlotFlowEditor.gen_id()
    PlotFlowEditor.max_uid = PlotFlowEditor.max_uid + 1
    return PlotFlowEditor.max_uid
end

function PlotFlowEditor.reset()
    PlotFlowEditor.nodes = {}
    PlotFlowEditor.edges = {}
    PlotFlowEditor.groups = {}
    PlotFlowEditor.max_uid = 0
    PlotFlowEditor.selected_node = nil
    PlotFlowEditor.selected_edge = nil
    PlotFlowEditor.undo_stack = {}
    PlotFlowEditor.redo_stack = {}
    PlotFlowEditor.simulation = {
        active = false, current_node = nil, visited = {}, stack = {},
        snapshot = nil, paused = true,
    }
    PlotFlowEditor.dirty = true
end

function PlotFlowEditor.push_undo(snapshot)
    table.insert(PlotFlowEditor.undo_stack, snapshot)
    if #PlotFlowEditor.undo_stack > 100 then
        table.remove(PlotFlowEditor.undo_stack, 1)
    end
    PlotFlowEditor.redo_stack = {}
end

function PlotFlowEditor.snapshot_state()
    return {
        nodes = Toolkit.deep_copy(PlotFlowEditor.nodes),
        edges = Toolkit.deep_copy(PlotFlowEditor.edges),
        groups = Toolkit.deep_copy(PlotFlowEditor.groups),
        max_uid = PlotFlowEditor.max_uid,
    }
end

function PlotFlowEditor.restore_state(state)
    PlotFlowEditor.nodes = state.nodes
    PlotFlowEditor.edges = state.edges
    PlotFlowEditor.groups = state.groups
    PlotFlowEditor.max_uid = state.max_uid
end

function PlotFlowEditor.track_edit()
    PlotFlowEditor.push_undo(PlotFlowEditor.snapshot_state())
    PlotFlowEditor.dirty = true
end

function PlotFlowEditor.undo()
    if #PlotFlowEditor.undo_stack == 0 then return end
    local current = PlotFlowEditor.snapshot_state()
    table.insert(PlotFlowEditor.redo_stack, current)
    local prev = table.remove(PlotFlowEditor.undo_stack)
    PlotFlowEditor.restore_state(prev)
    PlotFlowEditor.dirty = true
    PlotFlowLog.info("撤销操作")
end

function PlotFlowEditor.redo()
    if #PlotFlowEditor.redo_stack == 0 then return end
    local current = PlotFlowEditor.snapshot_state()
    table.insert(PlotFlowEditor.undo_stack, current)
    local nxt = table.remove(PlotFlowEditor.redo_stack)
    PlotFlowEditor.restore_state(nxt)
    PlotFlowEditor.dirty = true
    PlotFlowLog.info("重做操作")
end

-- ========================================================
-- 节点/连线/分组增删
-- ========================================================
function PlotFlowEditor.create_node(type_id, position, extra_data)
    local def = PlotFlowNodeTypes.get(type_id)
    if not def then return nil end
    PlotFlowEditor.track_edit()
    local id = PlotFlowEditor.gen_id()
    local data
    if def.default_data then
        local ok, d = pcall(def.default_data)
        if ok and d then data = d else data = {} end
    else
        data = {}
    end
    if extra_data then
        for k, v in pairs(extra_data) do data[k] = v end
    end
    local node = {
        id = id,
        type_id = type_id,
        position = {x = position and position.x or 100, y = position and position.y or 100},
        title = def.name or type_id,
        data = data,
        input_pins = {},
        output_pins = {},
        collapsed = false,
    }
    PlotFlowEditor.nodes[id] = node
    PlotFlowEditor.selected_node = id
    PlotFlowLog.info("创建节点：" .. node.title)
    return node
end

function PlotFlowEditor.delete_node(id)
    if not PlotFlowEditor.nodes[id] then return end
    PlotFlowEditor.track_edit()
    -- 移除相关边
    local to_remove = {}
    for eid, edge in pairs(PlotFlowEditor.edges) do
        if edge.source == id or edge.target == id then
            table.insert(to_remove, eid)
        end
    end
    for _, eid in ipairs(to_remove) do
        PlotFlowEditor.edges[eid] = nil
    end
    PlotFlowEditor.nodes[id] = nil
    if PlotFlowEditor.selected_node == id then PlotFlowEditor.selected_node = nil end
    PlotFlowLog.info("删除节点")
end

function PlotFlowEditor.delete_edge(id)
    if not PlotFlowEditor.edges[id] then return end
    PlotFlowEditor.track_edit()
    PlotFlowEditor.edges[id] = nil
    if PlotFlowEditor.selected_edge == id then PlotFlowEditor.selected_edge = nil end
end

function PlotFlowEditor.add_edge(source_id, source_pin, target_id, target_pin, condition)
    if not PlotFlowEditor.nodes[source_id] or not PlotFlowEditor.nodes[target_id] then return end
    PlotFlowEditor.track_edit()
    local id = PlotFlowEditor.gen_id()
    PlotFlowEditor.edges[id] = {
        id = id, source = source_id, source_pin = source_pin,
        target = target_id, target_pin = target_pin,
        condition = condition or "",
    }
    return id
end

function PlotFlowEditor.add_group(x, y, w, h, title)
    PlotFlowEditor.track_edit()
    local id = PlotFlowEditor.gen_id()
    PlotFlowEditor.groups[id] = {
        id = id, x = x or 0, y = y or 0, w = w or 200, h = h or 200,
        title = title or "分组", color = Toolkit.im_color4(60, 110, 180, 255),
        collapsed = false,
    }
    return id
end

function PlotFlowEditor.delete_group(id)
    if PlotFlowEditor.groups[id] then
        PlotFlowEditor.track_edit()
        PlotFlowEditor.groups[id] = nil
    end
end

-- ========================================================
-- 项目保存/加载 (.plotflow)
-- ========================================================
function PlotFlowEditor.save_project(path)
    path = path or PlotFlowEditor.current_path
    if not path then path = "project.plotflow" end
    local dump = {
        project_id = PlotFlowEditor.project_id or "plotflow_" .. tostring(os.time()),
        project_name = PlotFlowEditor.project_name,
        format_version = "1.0",
        created_at = os.date("%Y-%m-%dT%H:%M:%S"),
        variables = {},
        nodes = {},
        edges = {},
        groups = {},
        viewport = {zoom = PlotFlowEditor.zoom, pan_x = PlotFlowEditor.pan.x, pan_y = PlotFlowEditor.pan.y},
        settings = {dark_mode = PlotFlowEditor.is_dark, show_grid = PlotFlowEditor.show_grid, grid_size = PlotFlowEditor.grid_size},
    }
    for _, v in ipairs(PlotFlowVars.list) do
        table.insert(dump.variables, {
            name = v.name, type = v.type, value = v.value, description = v.description or "",
            enum_values = v.enum_values,
        })
    end
    for id, n in pairs(PlotFlowEditor.nodes) do
        local entry = {
            id = id, type_id = n.type_id, position = n.position,
            title = n.title, data = n.data,
            input_pins = {}, output_pins = {},
            collapsed = n.collapsed,
        }
        for _, p in ipairs(n.input_pins or {}) do
            table.insert(entry.input_pins, {id = p.id, key = p.key, label = p.label})
        end
        for _, p in ipairs(n.output_pins or {}) do
            table.insert(entry.output_pins, {id = p.id, key = p.key, label = p.label})
        end
        table.insert(dump.nodes, entry)
    end
    for id, e in pairs(PlotFlowEditor.edges) do
        table.insert(dump.edges, {
            id = id, source = e.source, source_pin = e.source_pin,
            target = e.target, target_pin = e.target_pin,
            condition = e.condition,
        })
    end
    for id, g in pairs(PlotFlowEditor.groups) do
        table.insert(dump.groups, {
            id = id, x = g.x, y = g.y, w = g.w, h = g.h, title = g.title, color = g.color, collapsed = g.collapsed,
        })
    end
    local text = Toolkit.json_encode(dump)
    if not text then
        PlotFlowLog.error("序列化失败")
        return false
    end
    local ok = Toolkit.write_text(path, text)
    if not ok then
        PlotFlowLog.error("保存失败：" .. tostring(path))
        return false
    end
    PlotFlowEditor.current_path = path
    PlotFlowEditor.project_name = rl.GetFileNameWithoutExt(path) or PlotFlowEditor.project_name
    PlotFlowEditor.dirty = false
    PlotFlowLog.success("项目已保存：" .. path)
    return true
end

function PlotFlowEditor.load_project(path)
    if not Toolkit.file_exists(path) then
        PlotFlowLog.warn("文件不存在，创建新项目")
        return false
    end
    local text = Toolkit.read_text(path)
    if not text then
        PlotFlowLog.error("读取失败：" .. tostring(path))
        return false
    end
    local data = Toolkit.json_decode(text)
    if not data or type(data) ~= "table" then
        PlotFlowLog.error("解析 JSON 失败")
        return false
    end
    PlotFlowEditor.reset()
    PlotFlowVars.clear()
    PlotFlowEditor.project_name = data.project_name or rl.GetFileNameWithoutExt(path) or "项目"
    PlotFlowEditor.project_id = data.project_id
    -- 变量
    for _, v in ipairs(data.variables or {}) do
        local nv = {
            name = v.name, type = v.type or "number",
            value = v.value, description = v.description or "",
            enum_values = v.enum_values,
        }
        table.insert(PlotFlowVars.list, nv)
        PlotFlowVars.name_index[nv.name] = nv
    end
    -- 节点
    for _, n in ipairs(data.nodes or {}) do
        local def = PlotFlowNodeTypes.get(n.type_id)
        if def then
            local node = {
                id = n.id, type_id = n.type_id,
                position = {x = (n.position and n.position.x) or 0, y = (n.position and n.position.y) or 0},
                title = n.title or (def and def.name) or n.type_id,
                data = n.data or {},
                input_pins = n.input_pins or {},
                output_pins = n.output_pins or {},
                collapsed = n.collapsed or false,
            }
            PlotFlowEditor.nodes[n.id] = node
            if n.id > PlotFlowEditor.max_uid then PlotFlowEditor.max_uid = n.id end
        end
    end
    for _, e in ipairs(data.edges or {}) do
        PlotFlowEditor.edges[e.id] = {
            id = e.id, source = e.source, source_pin = e.source_pin,
            target = e.target, target_pin = e.target_pin,
            condition = e.condition or "",
        }
        if e.id > PlotFlowEditor.max_uid then PlotFlowEditor.max_uid = e.id end
    end
    for _, g in ipairs(data.groups or {}) do
        PlotFlowEditor.groups[g.id] = {
            id = g.id, x = g.x, y = g.y, w = g.w, h = g.h, title = g.title,
            color = g.color, collapsed = g.collapsed,
        }
    end
    if data.settings then
        PlotFlowEditor.is_dark = data.settings.dark_mode ~= false
        PlotFlowEditor.show_grid = data.settings.show_grid ~= false
        PlotFlowEditor.grid_size = data.settings.grid_size or 20
    end
    if data.viewport then
        PlotFlowEditor.zoom = data.viewport.zoom or 1
    end
    PlotFlowEditor.current_path = path
    PlotFlowEditor.dirty = false
    PlotFlowLog.success("已加载：" .. path)
    return true
end

function PlotFlowEditor.new_project()
    PlotFlowEditor.reset()
    PlotFlowVars.clear()
    PlotFlowEditor.project_name = "未命名项目"
    PlotFlowEditor.current_path = nil
    PlotFlowEditor.project_id = "plotflow_" .. tostring(os.time())
    PlotFlowEditor.create_node("start", {x = 100, y = 200})
    PlotFlowEditor.dirty = true
end

-- ========================================================
-- 逻辑校验工具
-- ========================================================
PlotFlowValidator = {}

function PlotFlowValidator.run()
    local issues = {}
    local nodes = PlotFlowEditor.nodes
    local edges = PlotFlowEditor.edges
    -- 收集入度/出度
    local in_deg = {}
    local out_deg = {}
    for id, _ in pairs(nodes) do in_deg[id] = 0; out_deg[id] = 0 end
    for _, e in pairs(edges) do
        out_deg[e.source] = (out_deg[e.source] or 0) + 1
        in_deg[e.target] = (in_deg[e.target] or 0) + 1
    end
    -- 找到起始节点（type == start）
    local start_count = 0
    local start_nodes = {}
    for id, n in pairs(nodes) do
        if n.type_id == "start" then
            start_count = start_count + 1
            table.insert(start_nodes, id)
        end
    end
    if start_count == 0 then
        table.insert(issues, {level = "error", msg = "缺少开始节点"})
    elseif start_count > 1 then
        table.insert(issues, {level = "warning", msg = string.format("存在 %d 个开始节点", start_count)})
    end
    -- 不可达节点
    local reachable = {}
    local function walk(node_id)
        if reachable[node_id] then return end
        reachable[node_id] = true
        for _, e in pairs(edges) do
            if e.source == node_id then walk(e.target) end
        end
    end
    for _, sid in ipairs(start_nodes) do walk(sid) end
    for id, _ in pairs(nodes) do
        if not reachable[id] then
            table.insert(issues, {level = "warning", msg = "节点不可达：" .. (nodes[id].title or nodes[id].type_id), node_id = id})
        end
    end
    -- 无出口死胡同
    for id, n in pairs(nodes) do
        if out_deg[id] == 0 and n.type_id ~= "ending" then
            table.insert(issues, {level = "warning", msg = "节点无后续分支：" .. (n.title or n.type_id), node_id = id})
        end
    end
    -- 循环检测
    local WHITE, GRAY, BLACK = 0, 1, 2
    local color = {}
    for id, _ in pairs(nodes) do color[id] = WHITE end
    local cycle_nodes = {}
    local function dfs(u, stack)
        color[u] = GRAY
        for _, e in pairs(edges) do
            if e.source == u then
                local v = e.target
                if color[v] == GRAY then
                    local cyc = {}
                    local found = false
                    for _, node in ipairs(stack) do
                        if node == v then found = true end
                        if found then table.insert(cyc, node) end
                    end
                    table.insert(cyc, v)
                    table.insert(cycle_nodes, cyc)
                elseif color[v] == WHITE then
                    table.insert(stack, v)
                    dfs(v, stack)
                    table.remove(stack)
                end
            end
        end
        color[u] = BLACK
    end
    for id, _ in pairs(nodes) do
        if color[id] == WHITE then
            dfs(id, {id})
        end
    end
    for _, cyc in ipairs(cycle_nodes) do
        local names = {}
        for _, nid in ipairs(cyc) do
            table.insert(names, nodes[nid] and nodes[nid].title or tostring(nid))
        end
        table.insert(issues, {level = "warning", msg = "循环：" .. table.concat(names, " -> "), node_id = cyc[1]})
    end
    -- 结局统计
    local ending_nodes = {}
    for id, n in pairs(nodes) do
        if n.type_id == "ending" then
            table.insert(ending_nodes, n)
        end
    end
    table.insert(issues, {level = "info", msg = string.format("总计 %d 个结局节点", #ending_nodes)})
    for _, n in ipairs(ending_nodes) do
        local kind = n.data and n.data.ending_kind or "普通"
        table.insert(issues, {level = "info", msg = string.format("  - [%s] %s", kind, n.title or n.type_id)})
    end
    -- 输出
    PlotFlowLog.push(string.format("校验完成，发现 %d 个问题", #issues))
    return issues
end

-- ========================================================
-- 自动布局（分层拓扑）
-- ========================================================
PlotFlowAutoLayout = {}

function PlotFlowAutoLayout.run()
    local nodes = PlotFlowEditor.nodes
    local edges = PlotFlowEditor.edges
    if not next(nodes) then return end

    PlotFlowEditor.track_edit()
    -- 计算每节点入度
    local in_deg = {}
    for id, _ in pairs(nodes) do in_deg[id] = 0 end
    for _, e in pairs(edges) do
        in_deg[e.target] = (in_deg[e.target] or 0) + 1
    end
    -- 拓扑分层（Kahn）
    local layers = {}
    local queue = {}
    local remaining = {}
    for id, d in pairs(in_deg) do remaining[id] = d end
    -- 第一层：入度为0或start节点
    for id, n in pairs(nodes) do
        if n.type_id == "start" or in_deg[id] == 0 then
            table.insert(queue, id)
            remaining[id] = nil
        end
    end
    if #queue == 0 then
        -- 兜底：所有节点放到第一层
        for id, _ in pairs(nodes) do table.insert(queue, id) end
    end
    while #queue > 0 do
        local cur = {}
        -- 复制
        local layer_list = {}
        for _, id in ipairs(queue) do table.insert(layer_list, id) end
        table.insert(layers, layer_list)
        -- 下一层
        local next_q = {}
        for _, id in ipairs(queue) do
            for _, e in pairs(edges) do
                if e.source == id then
                    local t = e.target
                    if remaining[t] ~= nil then
                        remaining[t] = remaining[t] - 1
                        if remaining[t] <= 0 then
                            remaining[t] = nil
                            table.insert(next_q, t)
                        end
                    end
                end
            end
        end
        queue = next_q
    end
    -- 应用位置
    local x_start = 80
    local y_start = 80
    local x_step = 260
    local y_step = 120
    for li, layer in ipairs(layers) do
        for ni, id in ipairs(layer) do
            nodes[id].position.x = x_start + (li - 1) * x_step
            nodes[id].position.y = y_start + (ni - 1) * y_step
        end
    end
    PlotFlowLog.success("自动布局完成")
end

-- ========================================================
-- 导出（PNG/CSV/HTML）
-- ========================================================
PlotFlowExporter = {}

function PlotFlowExporter.csv(path)
    local lines = {"id,type,title,x,y,data_json"}
    for id, n in pairs(PlotFlowEditor.nodes) do
        local data_str = Toolkit.json_encode(n.data or {}) or "{}"
        data_str = string.gsub(data_str, '"', '""')
        table.insert(lines, string.format('%d,"%s","%s",%.2f,%.2f,"%s"',
            id, n.type_id, n.title or "", n.position.x, n.position.y, data_str))
    end
    local ok = Toolkit.write_text(path, table.concat(lines, "\n"))
    if ok then PlotFlowLog.success("CSV 导出：" .. path) end
end

function PlotFlowExporter.json(path)
    return PlotFlowEditor.save_project(path)
end

function PlotFlowExporter.html(path)
    local nodes_json = {}
    local edges_json = {}
    for id, n in pairs(PlotFlowEditor.nodes) do
        local title_s = (n.title or ""):gsub("\\", "\\\\"):gsub('"', '\\"')
        table.insert(nodes_json, string.format(
            '{id:%d,type:"%s",title:"%s",x:%.2f,y:%.2f}',
            id, n.type_id, title_s, n.position.x, n.position.y
        ))
    end
    for id, e in pairs(PlotFlowEditor.edges) do
        local cond_s = (e.condition or ""):gsub("\\", "\\\\"):gsub('"', '\\"')
        table.insert(edges_json, string.format(
            '{id:%d,from:%d,to:%d,cond:"%s"}',
            id, e.source, e.target, cond_s
        ))
    end
    local vars_json = {}
    for _, v in ipairs(PlotFlowVars.list) do
        local name_s = v.name:gsub("\\", "\\\\"):gsub('"', '\\"')
        local val_s
        if v.type == "string" then
            val_s = '"' .. tostring(v.value or ""):gsub("\\", "\\\\"):gsub('"', '\\"') .. '"'
        elseif v.value == true then
            val_s = "true"
        elseif v.value == false then
            val_s = "false"
        else
            val_s = tostring(v.value or 0)
        end
        table.insert(vars_json, string.format(
            '{name:"%s",type:"%s",value:%s}',
            name_s, v.type or "number", val_s
        ))
    end
    local project_title = PlotFlowEditor.project_name or "PlotFlow Project"
    local title_s = project_title:gsub("\\", "\\\\"):gsub('"', '\\"')
    local html = [[
<!DOCTYPE html>
<html><head><meta charset="utf-8"><title>]] .. title_s .. [[</title>
<style>
body{font-family:sans-serif;background:#1e1e2e;color:#cdd6f4;padding:20px;}
h1{color:#89b4fa;}
.panel{background:#313244;padding:16px;border-radius:8px;margin-bottom:12px;}
button{background:#89b4fa;color:#1e1e2e;border:none;padding:8px 16px;border-radius:4px;cursor:pointer;font-weight:bold;margin:4px;}
button:hover{background:#b4befe;}
#log{background:#11111b;padding:12px;border-radius:6px;min-height:80px;}
#vars{display:flex;flex-wrap:wrap;gap:8px;}
.var{background:#45475a;padding:6px 12px;border-radius:4px;}
</style></head><body>
<h1>]] .. title_s .. [[</h1>
<div class="panel"><h3>交互式预览</h3>
<div id="vars"></div>
<div id="current"></div>
<div id="choices"></div>
<div id="log"></div>
<button onclick="reset_sim()">重新开始</button>
</div>
<script>
const nodes = [];
]] .. table.concat(nodes_json, ",\n") .. [[];
const edges = [];
]] .. table.concat(edges_json, ",\n") .. [[];
const initial_vars = [];
]] .. table.concat(vars_json, ",\n") .. [[];
let state = {vars: {}, current: null, log_lines: []};
function node_by_id(id){ return nodes.find(n=>n.id===id); }
function reset_sim(){
  state.vars = {};
  for(const v of initial_vars){
    if(v.type==="string") state.vars[v.name]=String(v.value);
    else if(v.type==="bool") state.vars[v.name]=(v.value===true);
    else state.vars[v.name]=Number(v.value);
  }
  state.log_lines = [];
  const start = nodes.find(n=>n.type==="start");
  state.current = start ? start.id : null;
  render();
}
function eval_cond(expr){
  if(!expr || expr==="") return true;
  try{
    let code = expr;
    for(const k in state.vars){
      const v = state.vars[k];
      let val;
      if(typeof v==="string") val = '"'+v.replace(/"/g,'\\"')+'"';
      else if(v===true) val = "true";
      else if(v===false) val = "false";
      else val = String(v);
      code = code.split(k).join("("+val+")");
    }
    return (new Function("return ("+code+")"))();
  }catch(e){ return true; }
}
function log(msg){ state.log_lines.push(msg); }
function advance(){
  const n = node_by_id(state.current);
  if(!n) return;
  log("进入: "+(n.title||n.type));
  const next = [];
  for(let i=0;i<edges.length;i++){
    const e = edges[i];
    if(e.from===state.current && eval_cond(e.cond)) next.push(e);
  }
  if(next.length===0){ log("流程结束"); render(); return; }
  if(next.length===1){ state.current = next[0].to; advance(); return; }
  render(next);
}
function choose(id){ state.current = id; advance(); }
function render(choices){
  const cur = node_by_id(state.current);
  const curDiv = document.getElementById("current");
  curDiv.innerHTML = cur ? ("<h2>当前："+(cur.title||cur.type)+"</h2>") : "<h2>（请点击重新开始）</h2>";
  const varDiv = document.getElementById("vars");
  varDiv.innerHTML = "";
  for(const k in state.vars){
    const span = document.createElement("span");
    span.className = "var";
    span.textContent = k + " = " + state.vars[k];
    varDiv.appendChild(span);
  }
  const choiceDiv = document.getElementById("choices");
  choiceDiv.innerHTML = "";
  if(choices && choices.length>0){
    for(let i=0;i<choices.length;i++){
      const c = choices[i];
      const to = node_by_id(c.to);
      const btn = document.createElement("button");
      btn.textContent = (to && to.title) || ("跳到 "+c.to);
      btn.onclick = function(){ choose(c.to); };
      choiceDiv.appendChild(btn);
    }
  } else if(cur){
    const btn = document.createElement("button");
    btn.textContent = "继续";
    btn.onclick = advance;
    choiceDiv.appendChild(btn);
  }
  document.getElementById("log").innerHTML = state.log_lines.map(function(l){ return "<div>* "+l+"</div>"; }).join("");
}
reset_sim();
</script></body></html>]]
    local ok = Toolkit.write_text(path, html)
    if ok then PlotFlowLog.success("HTML 导出：" .. path) end
end

-- ========================================================
-- 模拟预览
-- ========================================================
PlotFlowSimulation = {}

function PlotFlowSimulation.start()
    local nodes = PlotFlowEditor.nodes
    -- 找到 start 节点
    local start = nil
    for id, n in pairs(nodes) do
        if n.type_id == "start" then start = id; break end
    end
    if not start then
        PlotFlowLog.warn("找不到开始节点，无法启动模拟")
        return
    end
    PlotFlowEditor.simulation = {
        active = true, current_node = start, visited = {},
        vars_snapshot = Toolkit.deep_copy(PlotFlowVars.list),
        stack = {}, paused = false,
    }
    PlotFlowLog.success("模拟已启动，当前：" .. (nodes[start].title or "开始"))
end

function PlotFlowSimulation.step()
    local sim = PlotFlowEditor.simulation
    if not sim.active then return end
    local cur = sim.current_node
    if not cur then return end
    local cur_node = PlotFlowEditor.nodes[cur]
    if not cur_node then return end
    sim.visited[cur] = true
    table.insert(sim.stack, cur)
    -- 如果是条件节点则判定分支
    local outgoing = {}
    for _, e in pairs(PlotFlowEditor.edges) do
        if e.source == cur then
            local ok, cond_ok
            cond_ok = true
            if cur_node.type_id == "branch" and e.condition and e.condition ~= "" then
                cond_ok = PlotFlowVars.eval_condition(e.condition)
            elseif cur_node.type_id == "choice" and e.condition and e.condition ~= "" then
                    cond_ok = PlotFlowVars.eval_condition(e.condition)
            end
            if cond_ok then table.insert(outgoing, e) end
        end
    end
    if #outgoing == 0 then
        PlotFlowLog.info("模拟到达终点")
        sim.active = false
        return
    end
    if #outgoing == 1 then
        sim.current_node = outgoing[1].target
        return
    end
    -- 多个分支 -> 暂停等待用户选择
    sim.paused = true
    sim.pending_choices = outgoing
    PlotFlowLog.info("等待选择，共 " .. #outgoing .. " 个选项")
end

function PlotFlowSimulation.choose(idx)
    local sim = PlotFlowEditor.simulation
    if not sim.paused_choices or not sim.paused_choices[idx] then return end
    sim.current_node = sim.paused_choices[idx].target
    sim.paused = false
    sim.paused_choices = nil
end

function PlotFlowSimulation.reset()
    PlotFlowEditor.simulation = {
        active = false, current_node = nil, visited = {}, stack = {},
    }
    PlotFlowLog.info("模拟已重置")
end

-- ========================================================
-- 三栏布局 + 画布渲染
-- ========================================================
PlotFlowUI = {}

local s_flags = imgui and imgui.WindowFlags and imgui.WindowFlags.NoCollapse or 0

function PlotFlowUI.render()
    local vp = imgui.GetMainViewport()
    local pad = 8
    -- 左侧 左侧节点库+变量面板
    if imgui.Begin("节点库 / 变量", nil, 0) then
        PlotFlowUI.render_left_panel()
        imgui.End()
    end
    -- 中间主画布
    if imgui.Begin("流程图 - " .. (PlotFlowEditor.project_name or "未命名"), nil, 0) then
        PlotFlowUI.render_canvas()
        imgui.End()
    end
    -- 右侧属性面板
    if imgui.Begin("属性", nil, 0) then
        PlotFlowUI.render_inspector()
        imgui.End()
    end
    -- 底部控制台
    if imgui.Begin("控制台 / 校验日志", nil, 0) then
        PlotFlowUI.render_console()
        imgui.End()
    end
end

-- 渲染左侧面板：节点库 + 全局变量
function PlotFlowUI.render_left_panel()
    local category_list = PlotFlowNodeTypes.list_categories()
    imgui.Text("节点库（拖拽节点到画布创建")
    imgui.Separator()
    for _, cat in ipairs(category_list) do
        if imgui.CollapsingHeader(cat.name) then
            for _, def in ipairs(cat.defs) do
                local label = string.format("%s##%s", def.name, def.type_id)
                if imgui.Selectable_Bool(label, false, 0, imgui.ImVec2(0, 0)) then
                    local canvas_center = {x = 200, y = 200}
                    PlotFlowEditor.create_node(def.type_id, canvas_center)
                end
                if imgui.BeginItemTooltip() then
                    imgui.Text(def.description or def.name)
                    imgui.EndTooltip()
                end
            end
        end
    end
    imgui.Separator()
    imgui.Text("全局变量")
    if imgui.Button("新增变量##addvar") then
        local v = {name = "var" .. tostring(#PlotFlowVars.list + 1), type = "number", value = 0, description = ""}
        PlotFlowVars.add(v)
        PlotFlowEditor.dirty = true
    end
    local to_remove = nil
    for i, v in ipairs(PlotFlowVars.list) do
        imgui.PushID(i)
        local name_changed, new_name = imgui.InputText("名称", v.name, 64)
        if name_changed then v.name = new_name; PlotFlowEditor.dirty = true end
        local type_changed, new_type = imgui.InputText("类型", v.type, 32)
        if type_changed then v.type = new_type; PlotFlowEditor.dirty = true end
        if v.type == "number" then
            local val_changed, new_val = imgui.InputFloat("值", v.value, 0, 0, "%.2f")
            if val_changed then v.value = new_val; PlotFlowEditor.dirty = true end
        elseif v.type == "bool" then
            local changed, nv = imgui.Checkbox("值", v.value)
            if changed then v.value = nv; PlotFlowEditor.dirty = true end
        elseif v.type == "string" then
            local changed, nv = imgui.InputText("值", v.value, 256)
            if changed then v.value = nv; PlotFlowEditor.dirty = true end
        end
        if imgui.Button("删除") then to_remove = i end
        imgui.PopID()
        imgui.Separator()
    end
    if to_remove then PlotFlowVars.remove(to_remove); PlotFlowEditor.dirty = true end
end

-- 中间画布：渲染节点图编辑器
function PlotFlowUI.render_canvas()
    -- 工具栏
    if imgui.Button("保存") then PlotFlowEditor.save_project(PlotFlowEditor.current_path or "project.plotflow") end
    imgui.SameLine()
    if imgui.Button("打开") then
        local file, ok = imgui.InputText("##path", PlotFlowEditor.current_path or "project.plotflow", 256)
        -- 简化：直接尝试打开固定路径
    end
    imgui.SameLine()
    if imgui.Button("另存为") then
        local path = "project_" .. tostring(os.time()) .. ".plotflow"
        PlotFlowEditor.save_project(path)
    end
    imgui.SameLine()
    if imgui.Button("撤销") then PlotFlowEditor.undo() end
    imgui.SameLine()
    if imgui.Button("重做") then PlotFlowEditor.redo() end
    imgui.SameLine()
    if imgui.Button("自动布局") then PlotFlowAutoLayout.run() end
    imgui.SameLine()
    if imgui.Button("校验逻辑") then local issues = PlotFlowValidator.run(); for _, i in ipairs(issues) do PlotFlowLog.push(i.msg, i.level, {node_id = i.node_id}) end end
    imgui.SameLine()
    if imgui.Button("模拟预览") then PlotFlowSimulation.start(); PlotFlowSimulation.step() end
    imgui.SameLine()
    if imgui.Button("导出 JSON") then PlotFlowExporter.json("export.json") end
    imgui.SameLine()
    if imgui.Button("导出 CSV") then PlotFlowExporter.csv("export.csv") end
    imgui.SameLine()
    if imgui.Button("导出 HTML") then PlotFlowExporter.html("export.html") end
    imgui.SameLine()
    local dk = imgui.Checkbox("暗色", PlotFlowEditor.is_dark)
    if dk then PlotFlowEditor.is_dark = not PlotFlowEditor.is_dark end
    imgui.SameLine()
    local sg = imgui.Checkbox("显示网格", PlotFlowEditor.show_grid)
    if sg then PlotFlowEditor.show_grid = not PlotFlowEditor.show_grid end
    imgui.Separator()
    -- 画布区域
    local canvas_pos = imgui.GetCursorScreenPos()
    local avail = imgui.GetContentRegionAvail()
    local canvas_size = imgui.ImVec2(math.max(400, avail.x), math.max(300, avail.y))
    -- 背景（带网格）
    local dl = imgui.GetWindowDrawList()
    local bg_r, bg_g, bg_b = 30, 30, 40
    if not PlotFlowEditor.is_dark then bg_r, bg_g, bg_b = 240, 240, 245 end
    dl:AddRectFilled(canvas_pos, imgui.ImVec2(canvas_pos.x + canvas_size.x, canvas_pos.y + canvas_size.y),
        imgui.GetColorU32(imgui.ImVec4(bg_r/255, bg_g/255, bg_b/255, 1.0)), 0)
    if PlotFlowEditor.show_grid then
        local gc_r, gc_g, gc_b = 60, 60, 80
        if not PlotFlowEditor.is_dark then gc_r, gc_g, gc_b = 200, 200, 210 end
        local gs = PlotFlowEditor.grid_size
        local end_x = canvas_pos.x + canvas_size.x
        local end_y = canvas_pos.y + canvas_size.y
        for x = 0, canvas_size.x, gs do
            dl:AddLine(imgui.ImVec2(canvas_pos.x + x, canvas_pos.y),
                imgui.ImVec2(canvas_pos.x + x, end_y),
                imgui.GetColorU32(imgui.ImVec4(gc_r/255, gc_g/255, gc_b/255, 0.3)), 1)
        end
        for y = 0, canvas_size.y, gs do
            dl:AddLine(imgui.ImVec2(canvas_pos.x, canvas_pos.y + y),
                imgui.ImVec2(end_x, canvas_pos.y + y),
                imgui.GetColorU32(imgui.ImVec4(gc_r/255, gc_g/255, gc_b/255, 0.3)), 1)
        end
    end
    local off_x, off_y = canvas_pos.x, canvas_pos.y
    -- 画节点
    for id, n in pairs(PlotFlowEditor.nodes) do
        local nx, ny = off_x + n.position.x, off_y + n.position.y
        local w, h = 180, (n.type_id == "comment" and 60 or 90)
        local def = PlotFlowNodeTypes.get(n.type_id)
        local hdr = def and def.color or Toolkit.im_color4(100,150,200,255)
        local body_r, body_g, body_b = 55, 58, 80
        if not PlotFlowEditor.is_dark then body_r, body_g, body_b = 220, 220, 230 end
        dl:AddRectFilled(imgui.ImVec2(nx, ny), imgui.ImVec2(nx + w, ny + h),
            imgui.GetColorU32(imgui.ImVec4(body_r/255, body_g/255, body_b/255, 1.0)), 6)
        dl:AddRectFilled(imgui.ImVec2(nx, ny), imgui.ImVec2(nx + w, ny + 22),
            imgui.GetColorU32(imgui.ImVec4(hdr.r/255, hdr.g/255, hdr.b/255, (hdr.a or 255)/255)), 6)
        dl:AddRect(imgui.ImVec2(nx, ny), imgui.ImVec2(nx + w, ny + h),
            imgui.GetColorU32(imgui.ImVec4(0.47, 0.47, 0.7, 1.0)), 6)
        dl:AddText(imgui.ImVec2(nx + 8, ny + 4),
            imgui.GetColorU32(imgui.ImVec4(0.94, 0.94, 0.98, 1.0)),
            tostring(n.title or n.type_id))
        if def and def.description then
            dl:AddText(imgui.ImVec2(nx + 8, ny + 32),
                imgui.GetColorU32(imgui.ImVec4(0.94, 0.94, 0.98, 1.0)),
                string.sub(def.description or "", 1, 50))
        end
        dl:AddCircleFilled(imgui.ImVec2(nx, ny + h/2), 5,
            imgui.GetColorU32(imgui.ImVec4(1.0, 0.78, 0.47, 1.0)))
        dl:AddCircleFilled(imgui.ImVec2(nx + w, ny + h/2), 5,
            imgui.GetColorU32(imgui.ImVec4(0.47, 1.0, 0.7, 1.0)))
        -- 点击检测
        if imgui.IsMouseClicked(0) then
            local mp = imgui.GetMousePos()
            if mp.x >= nx and mp.x <= nx + w and mp.y >= ny and mp.y <= ny + h then
                PlotFlowEditor.selected_node = id
            end
        end
        if id == PlotFlowEditor.selected_node then
            dl:AddRect(imgui.ImVec2(nx - 3, ny - 3), imgui.ImVec2(nx + w + 3, ny + h + 3),
                imgui.GetColorU32(imgui.ImVec4(1.0, 1.0, 0.0, 1.0)), 6)
        end
        if PlotFlowEditor.simulation.current_node == id then
            dl:AddRect(imgui.ImVec2(nx - 5, ny - 5), imgui.ImVec2(nx + w + 5, ny + h + 5),
                imgui.GetColorU32(imgui.ImVec4(0.39, 1.0, 0.39, 1.0)), 6)
        end
    end
    -- 画连线
    for _, e in pairs(PlotFlowEditor.edges) do
        local s = PlotFlowEditor.nodes[e.source]
        local t = PlotFlowEditor.nodes[e.target]
        if s and t then
            local sx = off_x + s.position.x + 180
            local sy = off_y + s.position.y + ((s.type_id == "comment" and 30 or 45))
            local tx = off_x + t.position.x
            local ty = off_y + t.position.y + ((t.type_id == "comment" and 30 or 45))
            local col
            if PlotFlowEditor.is_dark then
                col = imgui.GetColorU32(imgui.ImVec4(0.7, 0.78, 1.0, 1.0))
            else
                col = imgui.GetColorU32(imgui.ImVec4(0.31, 0.39, 0.7, 1.0))
            end
            dl:AddBezierCurve(imgui.ImVec2(sx, sy), imgui.ImVec2(sx + 60, sy),
                imgui.ImVec2(tx - 60, ty), imgui.ImVec2(tx, ty), col, 2)
            if PlotFlowEditor.simulation.visited and PlotFlowEditor.simulation.visited[e.source]
                and PlotFlowEditor.simulation.visited[e.target] then
                dl:AddBezierCurve(imgui.ImVec2(sx, sy), imgui.ImVec2(sx + 60, sy),
                    imgui.ImVec2(tx - 60, ty), imgui.ImVec2(tx, ty),
                    imgui.GetColorU32(imgui.ImVec4(0.39, 1.0, 0.58, 1.0)), 3)
            end
        end
    end
    imgui.Dummy(canvas_size)
    imgui.Separator()
    local cn, ce = 0, 0
    for _ in pairs(PlotFlowEditor.nodes) do cn = cn + 1 end
    for _ in pairs(PlotFlowEditor.edges) do ce = ce + 1 end
    imgui.Text(string.format("节点数: %d   连线数: %d", cn, ce))
end

-- 属性面板
function PlotFlowUI.render_inspector()
    local id = PlotFlowEditor.selected_node
    if not id or not PlotFlowEditor.nodes[id] then
        imgui.Text("选择节点以查看属性")
        return
    end
    local n = PlotFlowEditor.nodes[id]
    local def = PlotFlowNodeTypes.get(n.type_id)
    imgui.Text("节点ID: " .. tostring(id))
    imgui.Text("类型: " .. tostring(n.type_id))
    local changed_title = imgui.InputText("标题", n.title or "", 256)
    -- 尝试修改 data
    if def and type(def.on_inspector) == "function" then
        imgui.Separator()
        pcall(def.on_inspector, n)
    end
    if imgui.Button("删除节点##delete") then
        PlotFlowEditor.delete_node(id)
    end
    imgui.SameLine()
    if imgui.Button("连接到下一个节点##connect") then
        -- 简化：选择第二个节点后自动连线
        PlotFlowEditor._connecting_from = id
    end
    if PlotFlowEditor._connecting_from then
        imgui.Text("选择目标节点...")
        if imgui.Button("取消连线##cancel_connect") then PlotFlowEditor._connecting_from = nil end
        -- 点击选择目标
        if PlotFlowEditor._connecting_from ~= id and imgui.Button("连接到此节点##connect_here") then
            PlotFlowEditor.add_edge(PlotFlowEditor._connecting_from, "out", id, "in", "")
            PlotFlowEditor._connecting_from = nil
        end
    end
end

-- 控制台面板
function PlotFlowUI.render_console()
    if imgui.Button("清空") then PlotFlowLog.clear() end
    imgui.SameLine()
    if imgui.Button("校验项目") then
        local issues = PlotFlowValidator.run()
        for _, i in ipairs(issues) do
            PlotFlowLog.push(i.msg, i.level, {node_id = i.node_id})
        end
    end
    imgui.Separator()
    for _, e in ipairs(PlotFlowLog.entries) do
        local r, g, b, a = 220, 220, 250, 255
        if e.level == "error" then r, g, b = 255, 120, 120
        elseif e.level == "warning" then r, g, b = 255, 220, 120
        elseif e.level == "success" then r, g, b = 150, 255, 180
        else r, g, b = 200, 220, 255
        end
        imgui.TextColored(imgui.ImVec4(r/255, g/255, b/255, a/255),
            string.format("[%s] %s", e.level or "info", e.msg))
    end
end

-- ========================================================
-- 内置节点定义
-- ========================================================
local function register_builtin_nodes()
    -- 开始节点
    PlotFlowNodeTypes.register({
        type_id = "start", name = "开始", description = "流程入口",
        category = "结构", order = 1,
        icon = "navigation-fill", color = Toolkit.im_color4(80, 180, 120, 255),
        default_data = function() return {} end,
        on_inspector = function(n) end,
    })
    -- 结局节点
    PlotFlowNodeTypes.register({
        type_id = "ending", name = "结局", description = "流程结局点",
        category = "结构", order = 2,
        icon = "alert-fill", color = Toolkit.im_color4(200, 80, 80, 255),
        default_data = function() return {ending_kind = "普通"} end,
        on_inspector = function(n)
            local _c, nk = imgui.InputText("结局类型", n.data.ending_kind or "普通", 32)
            if _c then n.data.ending_kind = nk end
        end,
    })
    -- 注释节点
    PlotFlowNodeTypes.register({
        type_id = "comment", name = "注释", description = "文本注释",
        category = "结构", order = 3,
        icon = "file-paper-2-line", color = Toolkit.im_color4(230, 200, 120, 255),
        default_data = function() return {text = "注释内容"} end,
        on_inspector = function(n)
            local _c, nk = imgui.InputTextMultiline("内容", n.data.text or "", 512, imgui.ImVec2(0, 120))
            if _c then n.data.text = nk end
        end,
    })
    -- 对话节点
    PlotFlowNodeTypes.register({
        type_id = "dialogue", name = "对话", description = "角色对话",
        category = "剧情", order = 1,
        icon = "message-2-fill", color = Toolkit.im_color4(120, 180, 255, 255),
        default_data = function() return {speaker = "角色", text = "对话内容"} end,
        on_inspector = function(n)
            local _c, nk = imgui.InputText("角色", n.data.speaker or "", 64)
            if _c then n.data.speaker = nk end
            local _c2, nk2 = imgui.InputTextMultiline("文本", n.data.text or "", 1024, imgui.ImVec2(0, 100))
            if _c2 then n.data.text = nk2 end
        end,
    })
    -- 选项分支节点
    PlotFlowNodeTypes.register({
        type_id = "choice", name = "选项", description = "选项分支（多输出）",
        category = "剧情", order = 2,
        icon = "git-branch-fill", color = Toolkit.im_color4(200, 150, 255, 255),
        default_data = function() return {options = {}} end,
        on_inspector = function(n)
            imgui.Text("选项列表（连线时可配置条件）")
        end,
    })
    -- 条件判断节点
    PlotFlowNodeTypes.register({
        type_id = "branch", name = "条件判断", description = "条件判断（两分支",
        category = "剧情", order = 3,
        icon = "git-branch-fill", color = Toolkit.im_color4(255, 200, 120, 255),
        default_data = function() return {condition = ""} end,
        on_inspector = function(n)
            local _c, nk = imgui.InputTextMultiline("条件表达式 (如: score > 50)", n.data.condition or "", 512, imgui.ImVec2(0, 80))
            if _c then n.data.condition = nk end
            imgui.TextWrapped("示例: score > 10 && flag == true")
        end,
    })
    -- CG/演出节点
    PlotFlowNodeTypes.register({
        type_id = "cg", name = "CG/演出", description = "CG/演出",
        category = "剧情", order = 4,
        icon = "image-fill", color = Toolkit.im_color4(180, 150, 255, 255),
        default_data = function() return {description = "场景描述"} end,
        on_inspector = function(n)
            local _c, nk = imgui.InputTextMultiline("描述", n.data.description or "", 512, imgui.ImVec2(0, 80))
            if _c then n.data.description = nk end
        end,
    })
    -- 任务节点
    PlotFlowNodeTypes.register({
        type_id = "quest", name = "任务", description = "任务节点",
        category = "攻略", order = 1,
        icon = "file-add-fill", color = Toolkit.im_color4(120, 255, 180, 255),
        default_data = function() return {pre_condition = "", reward = ""} end,
        on_inspector = function(n)
            local _c1, nk1 = imgui.InputText("前置条件", n.data.pre_condition or "", 128)
            if _c1 then n.data.pre_condition = nk1 end
            local _c2, nk2 = imgui.InputText("奖励", n.data.reward or "", 128)
            if _c2 then n.data.reward = nk2 end
        end,
    })
    -- 战斗节点
    PlotFlowNodeTypes.register({
        type_id = "battle", name = "战斗", description = "战斗节点",
        category = "攻略", order = 2,
        icon = "sword", color = Toolkit.im_color4(255, 120, 120, 255),
        default_data = function() return {difficulty = "普通", drop = ""} end,
        on_inspector = function(n)
            local _c1, nk1 = imgui.InputText("难度", n.data.difficulty or "普通", 64)
            if _c1 then n.data.difficulty = nk1 end
            local _c2, nk2 = imgui.InputText("掉落", n.data.drop or "", 128)
            if _c2 then n.data.drop = nk2 end
        end,
    })
    -- 物品获取节点
    PlotFlowNodeTypes.register({
        type_id = "item", name = "物品获取", description = "获得物品",
        category = "攻略", order = 3,
        icon = "inbox-unarchive-fill", color = Toolkit.im_color4(255, 220, 120, 255),
        default_data = function() return {item = "物品"} end,
        on_inspector = function(n)
            local _c, nk = imgui.InputText("物品名称", n.data.item or "", 128)
            if _c then n.data.item = nk end
        end,
    })
    -- 地图跳转节点
    PlotFlowNodeTypes.register({
        type_id = "map", name = "地图跳转", description = "跳转到地图位置",
        category = "攻略", order = 4,
        icon = "navigation-fill", color = Toolkit.im_color4(160, 220, 255, 255),
        default_data = function() return {location = "地点"} end,
        on_inspector = function(n)
            local _c, nk = imgui.InputText("地点", n.data.location or "", 128)
            if _c then n.data.location = nk end
        end,
    })
    -- 子图节点
    PlotFlowNodeTypes.register({
        type_id = "subgraph", name = "子图", description = "跳转到子流程图",
        category = "攻略", order = 5,
        icon = "file-paper-2-line", color = Toolkit.im_color4(200, 220, 255, 255),
        default_data = function() return {name = "子图"} end,
        on_inspector = function(n)
            local _c, nk = imgui.InputText("子图名称", n.data.name or "", 128)
            if _c then n.data.name = nk end
        end,
    })
end

register_builtin_nodes()

-- ========================================================
-- 生命周期入口
-- ========================================================

function PlotFlowEditor.init()
    PlotFlowEditor.new_project()
    local sample_path = "project.plotflow"
    if Toolkit.file_exists(sample_path) then
        PlotFlowEditor.load_project(sample_path)
    end
    PlotFlowLog.success("PlotFlow 编辑器初始化完成")
end

function PlotFlowEditor.tick(dt)
    PlotFlowUI.render()
end

local module = {}

module.init = function()
    PlotFlowEditor.init()
    return module
end

module.run = function()
    while not rl.WindowShouldClose() do
        rl.PollInputEvents()
        if imgui and imgui.FrameController then
            imgui.FrameController.Begin()
        end
        local ok, err = pcall(function() PlotFlowEditor.tick(rl.GetFrameTime()) end)
        if not ok then
            PlotFlowLog.error("渲染错误: " .. tostring(err))
        end
        if imgui and imgui.FrameController then
            imgui.FrameController.End()
        end
        rl.BeginDrawing()
        rl.ClearBackground(rl.BLACK)
        rl.EndDrawing()
    end
end

module.tick = PlotFlowEditor.tick
module.editor = PlotFlowEditor
module.vars = PlotFlowVars
module.validator = PlotFlowValidator
module.simulation = PlotFlowSimulation
module.exporter = PlotFlowExporter
module.nodes = PlotFlowNodeTypes
module.log = PlotFlowLog

return module