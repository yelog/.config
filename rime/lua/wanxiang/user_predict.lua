-- user_predict.lua
-- https://github.com/amzxyz/rime-wanxiang
-- by amzxyz
-- 架构层: Processor (物理按键截取与逻辑分发) + Translator (候选词生成与上屏) + Filter (输入调频)
-- 算法层:
-- v1.1.0 (深度定制版：存得严，查得准，清得快)
-- 1. 瀑布流查询模型 (S-Gram -> 2-Gram 精确 -> 1-Gram 断崖回退 -> P-Gram 模糊抗抖动)
-- 2. 双重衰减排名 (时间指数衰减 + 频次基础权重)
-- 3. 数据淘汰系统 (P记录30天清理 + 1/2记录90天生命周期)
-- 4. 事务级回滚机制 (拦截上屏立即退格，复原上次数据库操作)
-- 5. LWW 智能合并 (导入数据时采用 Last Write Wins 策略，保留最新时间戳数据)
-- 6. ABA 防折返输入 (拦截如"你好"->"你好"的自我循环，减少数据库无效记录)
-- 7. 继承原生主动删除 (Ctrl+Del / Shift+Del 物理销毁当前候选词的多维关联)
-- 8. 语境隔离与时效防御 (精准识别标点断句，外加 5秒 语境超时自动熔断防穿透)
-- 9. 语气助词智能白名单 (特许“吧呢吗”等助词接标点的合法性，实现终结符平滑解耦)
-- 10. 跨平台双层按键防线 (针对移动端软键盘强删字节的底层特性，彻底免疫退格乱码)
-- 11. 融合前端联动删除机制 (捕获前端发送的 delete_notifier，实现点击/手势删词同步清除数据库)

local insert   = table.insert
local remove   = table.remove
local sort     = table.sort
local s_match  = string.match
local s_sub    = string.sub
local s_len    = string.len
local s_find   = string.find
local s_format = string.format
local tonumber = tonumber
local math_max = math.max
local math_min = math.min
local os_time  = os.time
local wanxiang = require("wanxiang/wanxiang")
local shared_reverted_code = ""
local shared_is_backspacing = false
-- 内部运行参数默认值 (会被外部 YAML 配置覆盖)
local CONFIG = {
    MAX_CANDIDATES      = 5,             
    MAX_PREDICTIONS     = 3,             
    EXPIRY_SECONDS      = 90 * 24 * 3600,
    P_EXPIRY_SECONDS    = 30 * 24 * 3600,
    MAX_MEMORY_BRANCHES = 15,            
    DECAY_RATE          = 0.85,          
    SCAN_LIMIT          = 80,            
    ENABLE_PREDICT_SPACE = false,  
    CONTEXT_TIMEOUT_MS  = 5000,
    ENABLE_POST_PREDICT = true,
    ENABLE_CONTEXT_REORDER = true,
    ENABLE_FALLBACK_REORDER = true,
    AI_HELPER           = "",
    AI_ENDPOINT         = "http://127.0.0.1:3425/v1/chat/completions",
    AI_MODEL            = "omlx/Transliteration-3.0-4B",
    AI_REQUEST_TIMEOUT_MS = 450,
    AI_MAX_CONTEXT      = 80,
    AI_MAX_CANDIDATE    = 24,
    AI_CACHE_DIR        = "",
    AI_MODE             = "precommit",
    AI_PROTOCOL         = "chat",
    AI_AUTO_TRIGGER     = false,
    AI_TRIGGER_KEY      = "Control+i",
    AI_MANUAL_WAIT_MS   = 700,
    AI_INPUT_SCHEME     = "auto",
    AI_INCLUDE_CONTEXT  = true,
    AI_COMMENT          = "✦ AI",
}
local is_after_number = false  --量词调频状态
-- 量词动态查找表与构建函数
local CLASSIFIER_LOOKUP = {}
-- 量词兜底字符串
local default_classifiers = "百千万亿个多只名位口头匹条群批伙张把件台部块根颗粒滴片朵面扇顶栋座所辆艘架盏支枝杆双对副套打串束排阵堆叠摞扎杯瓶盒包份碗锅盆桶袋罐盘次场局回趟顿番遍声项宗桩款步招年月天周岁秒分刻代期届任夜季本册篇首句段卷幅节堂门帖字行米寸尺里斤两吨克升元角毛笔"

local function build_classifier_lookup(str)
    CLASSIFIER_LOOKUP = {}
    if not str or str == "" then return end 
    for c in string.gmatch(str, "[%z\1-\127\194-\244][\128-\191]*") do
        if not s_match(c, "%s") then 
            CLASSIFIER_LOOKUP[c] = true
        end
    end
end
-- 语气助词白名单与高频句末白名单
local PARTICLE_WHITELIST = {
    ["吧"]=true, ["呢"]=true, ["吗"]=true, ["啦"]=true,
    ["嘛"]=true, ["呀"]=true, ["恩"]=true, ["欸"]=true,
    ["哒"]=true, ["哈"]=true, ["哇"]=true, ["啊"]=true,
    ["哦"]=true, ["噢"]=true, ["咯"]=true, ["呗"]=true,
    ["哟"]=true, ["呦"]=true, ["哎"]=true, ["嗯"]=true,
    ["么"]=true, ["啥"]=true, ["谁"]=true, ["哪"]=true,
    ["里"]=true, ["儿"]=true, ["了"]=true, ["的"]=true,
    ["过"]=true, ["好"]=true, ["行"]=true, ["对"]=true, ["成"]=true
}

local function is_tone_symbol(text) 
    return s_match(text, "^[！？，。～]+$") ~= nil 
end

local utf8_len = utf8 and utf8.len or function(str)
    local _, count = string.gsub(str, "[^\128-\191]", "")
    return count
end

local function utf8_tail(text, max_chars)
    if not text or max_chars <= 0 then return text or "" end
    local chars = {}
    for c in string.gmatch(text, "[%z\1-\127\194-\244][\128-\191]*") do
        insert(chars, c)
    end
    if #chars <= max_chars then return text end
    local first = #chars - max_chars + 1
    return table.concat(chars, "", first, #chars)
end

local PH_CHAR = "›"
local history = {}
local last_commit = ""
local last_commit_time = 0
local predict_count = 0
local is_predicting = false
local pending_cands = nil
local ai_candidate = nil
local ai_candidate_cache_path = nil
local ai_pending = nil
local ai_cache_dir = nil
local ai_request_seq = 0
local ai_manual_active = false
local ai_manual_input = ""

local function shell_quote(value)
    return "'" .. tostring(value or ""):gsub("'", "'\\''") .. "'"
end

local function trim_text(value)
    if not value then return "" end
    value = value:gsub("[\r\n]", " ")
    value = value:gsub("%s+", " ")
    value = value:gsub("^%s+", ""):gsub("%s+$", "")
    -- The helper already removes Chinese punctuation.  Keep this pattern
    -- ASCII-only because Lua character classes operate on bytes and a raw
    -- UTF-8 punctuation class could truncate the last byte of any CJK word.
    value = value:gsub("[!?;,]+$", "")
    return value
end

local function normalize_ai_output(value)
    value = trim_text(value)
    if value == "" then return nil end
    if CONFIG.AI_MAX_CANDIDATE > 0 and utf8_len(value) > CONFIG.AI_MAX_CANDIDATE then
        local chars = {}
        for c in string.gmatch(value, "[%z\1-\127\194-\244][\128-\191]*") do
            insert(chars, c)
            if #chars >= CONFIG.AI_MAX_CANDIDATE then break end
        end
        value = table.concat(chars)
    end
    return value ~= "" and value or nil
end

local function current_time_ms()
    return (rime_api and rime_api.get_time_ms and rime_api.get_time_ms()) or (os_time() * 1000)
end

local function ensure_ai_cache_dir()
    if ai_cache_dir then return ai_cache_dir end
    ai_cache_dir = CONFIG.AI_CACHE_DIR or ""
    if ai_cache_dir == "" and os and os.getenv then
        local home = os.getenv("HOME") or ""
        if home ~= "" then ai_cache_dir = home .. "/.cache/rime-ai-predict" end
    end
    if ai_cache_dir == "" then
        local user_dir = (rime_api and rime_api.get_user_data_dir and rime_api.get_user_data_dir()) or ""
        if user_dir ~= "" then ai_cache_dir = user_dir .. "/lua/ai_predict_cache" end
    end
    if ai_cache_dir == "" then return nil end
    if os and os.execute then
        os.execute("mkdir -p " .. shell_quote(ai_cache_dir) .. " >/dev/null 2>&1")
    end
    return ai_cache_dir
end

local function hash_ai_context(context)
    local hash = 2166136261
    for i = 1, #context do
        hash = (hash * 16777619 + string.byte(context, i)) % 4294967296
    end
    return s_format("%08x", hash)
end

local function ai_cache_paths(context, current_input, candidate_data)
    local dir = ensure_ai_cache_dir()
    if not dir then return nil end
    local key = table.concat({
        CONFIG.AI_MODE or "postcommit",
        CONFIG.AI_PROTOCOL,
        CONFIG.AI_INPUT_SCHEME or "auto",
        CONFIG.AI_INCLUDE_CONTEXT and "context" or "no-context",
        context or "",
        current_input or "",
        candidate_data or "",
        CONFIG.AI_ENDPOINT,
        CONFIG.AI_MODEL,
    }, "\0")
    local token = hash_ai_context(key)
    return dir .. "/" .. token .. ".cache", dir .. "/" .. token .. ".ready", dir .. "/" .. token .. ".tmp"
end

local function read_ai_file(path)
    local file = io and io.open and io.open(path, "r")
    if not file then return false, nil end
    local output = file:read("*a") or ""
    file:close()
    return true, normalize_ai_output(output)
end

local function write_ai_cache(path, candidate)
    if not path or not candidate or candidate == "" then return end
    local temp_path = path .. ".tmp"
    local file = io and io.open and io.open(temp_path, "w")
    if not file then return end
    file:write(candidate, "\n")
    file:close()
    if os and os.rename then os.rename(temp_path, path) end
end

local function launch_ai_job(context, current_input, candidate_data, tmp_path, ready_path)
    if not os or not os.execute then return false end
    local job = table.concat({
        shell_quote(CONFIG.AI_HELPER),
        "--context", shell_quote(context),
        "--input", shell_quote(current_input),
        candidate_data ~= "" and ("--candidates " .. shell_quote(candidate_data)) or "",
        "--protocol", shell_quote(CONFIG.AI_PROTOCOL),
        "--input-scheme", shell_quote(CONFIG.AI_INPUT_SCHEME),
        "--include-context", shell_quote(CONFIG.AI_INCLUDE_CONTEXT and "1" or "0"),
        "--endpoint", shell_quote(CONFIG.AI_ENDPOINT),
        "--model", shell_quote(CONFIG.AI_MODEL),
        "--timeout-ms", shell_quote(CONFIG.AI_REQUEST_TIMEOUT_MS),
        "--max-chars", shell_quote(CONFIG.AI_MAX_CANDIDATE),
        ">", shell_quote(tmp_path),
        "2>/dev/null",
        "&&", "mv", "-f", shell_quote(tmp_path), shell_quote(ready_path),
    }, " ")
    -- Detached from the short-lived shell spawned by os.execute so the
    -- request survives after Lua returns to the key-processing loop.
    os.execute("nohup sh -c " .. shell_quote(job) .. " >/dev/null 2>&1 &")
    return true
end

local function poll_ai_prediction(expected_input)
    if not ai_pending then return false end
    local pending = ai_pending
    if expected_input and pending.current_input ~= expected_input then return false end
    local ready_exists, candidate = read_ai_file(pending.ready_path)
    if ready_exists then
        ai_pending = nil
        if os and os.remove then os.remove(pending.ready_path) end
        if candidate then
            write_ai_cache(pending.cache_path, candidate)
            ai_candidate = candidate
            ai_candidate_cache_path = pending.cache_path
            return true
        end
        return false
    end

    if current_time_ms() > pending.deadline_ms then
        ai_pending = nil
        if os and os.remove then os.remove(pending.tmp_path) end
    end
    return false
end

local function clear_ai_candidate()
    ai_candidate = nil
    ai_candidate_cache_path = nil
end

local function clear_ai_manual_request()
    ai_manual_active = false
    ai_manual_input = ""
end

local function cancel_ai_prediction()
    if ai_pending and ai_pending.tmp_path and os and os.remove then
        os.remove(ai_pending.tmp_path)
    end
    ai_pending = nil
end

local function start_ai_prediction(context, current_input, candidate_data)
    context = context or ""
    current_input = current_input or ""
    candidate_data = candidate_data or ""
    if context == "" and current_input == "" then return false end
    if CONFIG.AI_HELPER == "" then return false end
    local cache_path, ready_path, tmp_path = ai_cache_paths(context, current_input, candidate_data)
    if not cache_path then return false end

    if ai_candidate_cache_path ~= cache_path then
        clear_ai_candidate()
    elseif ai_candidate then
        return true
    end

    local cache_exists, cached = read_ai_file(cache_path)
    if cache_exists then
        cancel_ai_prediction()
        if cached then
            ai_candidate = cached
            ai_candidate_cache_path = cache_path
        end
        return cached ~= nil
    end

    local ready_exists, ready_candidate = read_ai_file(ready_path)
    if ready_exists then
        if os and os.remove then os.remove(ready_path) end
        if ready_candidate then
            write_ai_cache(cache_path, ready_candidate)
            ai_candidate = ready_candidate
            ai_candidate_cache_path = cache_path
            cancel_ai_prediction()
            return true
        end
    end

    if ai_pending and ai_pending.cache_path == cache_path then return false end
    cancel_ai_prediction()
    if os and os.remove then os.remove(tmp_path) end
    if not launch_ai_job(context, current_input, candidate_data, tmp_path, ready_path) then return false end

    ai_request_seq = ai_request_seq + 1
    local wait_ms = math_max(CONFIG.AI_REQUEST_TIMEOUT_MS, 1000) + 1000
    ai_pending = {
        cache_path = cache_path,
        ready_path = ready_path,
        tmp_path = tmp_path,
        current_input = current_input,
        request_id = ai_request_seq,
        started_at = current_time_ms(),
        deadline_ms = current_time_ms() + wait_ms,
    }
    return false
end

local function build_ai_context()
    local context = table.concat(history, "")
    if context == "" then context = last_commit or "" end
    if CONFIG.AI_MAX_CONTEXT > 0 and #context > CONFIG.AI_MAX_CONTEXT then
        context = utf8_tail(context, CONFIG.AI_MAX_CONTEXT)
    end
    return context
end

local function build_ai_request_context()
    if not CONFIG.AI_INCLUDE_CONTEXT then return "" end
    return build_ai_context()
end

local function is_ai_precommit_input(input)
    if not input or #input < 2 or s_match(input, "^[a-z][a-z'0-9]*$") == nil then
        return false
    end
    -- A Xiaohe syllable is two letters.  Waiting for a complete syllable
    -- avoids sending transient one-letter prefixes to the transliteration
    -- model on every keystroke.
    if CONFIG.AI_INPUT_SCHEME == "xiaohe"
        and s_match(input, "^[a-z]+$") ~= nil
        and #input % 2 ~= 0 then
        return false
    end
    return true
end

local function collect_segment_candidates(seg)
    local menu = seg and seg.menu
    if not menu or not menu.candidate_count or not menu.get_candidate_at then return "" end

    local ok, count = pcall(function() return menu:candidate_count() end)
    if not ok or not count or count <= 0 then return "" end

    local candidates = {}
    local seen = {}
    local limit = math_min(count, 12)
    for index = 0, limit - 1 do
        local candidate_ok, candidate = pcall(function() return menu:get_candidate_at(index) end)
        if candidate_ok and candidate and candidate.text and candidate.type ~= "ai_predict" then
            local text = candidate.text
            if text ~= "" and not seen[text] then
                insert(candidates, text)
                seen[text] = true
            end
        end
    end
    return table.concat(candidates, "\n")
end

-- 动态加载 YAML 方案配置
local function load_config(env)
    local config = env.engine.schema.config
    if config then
        CONFIG.MAX_CANDIDATES      = config:get_int("user_predict/max_candidates") or 5
        CONFIG.MAX_PREDICTIONS     = config:get_int("user_predict/max_predictions") or 3
        CONFIG.EXPIRY_SECONDS      = (config:get_int("user_predict/expiry_days") or 90) * 86400
        CONFIG.MAX_MEMORY_BRANCHES = config:get_int("user_predict/max_memory_branches") or 15
        CONFIG.DECAY_RATE          = config:get_double("user_predict/decay_rate") or 0.85
        local ps_val = config:get_bool("user_predict/enable_predict_space")
        if ps_val ~= nil then CONFIG.ENABLE_PREDICT_SPACE = ps_val end
        local timeout_val = config:get_int("user_predict/context_timeout")
        if timeout_val ~= nil then CONFIG.CONTEXT_TIMEOUT_MS = timeout_val end
        local post_val = config:get_bool("user_predict/enable_post_predict")
        if post_val ~= nil then CONFIG.ENABLE_POST_PREDICT = post_val end
        local reorder_val = config:get_bool("user_predict/enable_context_reorder")
        if reorder_val ~= nil then CONFIG.ENABLE_CONTEXT_REORDER = reorder_val end
        local fallback_val = config:get_bool("user_predict/enable_fallback_reorder")
        if fallback_val ~= nil then CONFIG.ENABLE_FALLBACK_REORDER = fallback_val end
        CONFIG.AI_HELPER = config:get_string("ai_predict/helper") or ""
        CONFIG.AI_ENDPOINT = config:get_string("ai_predict/endpoint") or CONFIG.AI_ENDPOINT
        CONFIG.AI_MODEL = config:get_string("ai_predict/model") or CONFIG.AI_MODEL
        CONFIG.AI_REQUEST_TIMEOUT_MS = config:get_int("ai_predict/request_timeout_ms") or CONFIG.AI_REQUEST_TIMEOUT_MS
        CONFIG.AI_MAX_CONTEXT = config:get_int("ai_predict/max_context") or CONFIG.AI_MAX_CONTEXT
        CONFIG.AI_MAX_CANDIDATE = config:get_int("ai_predict/max_candidate_length") or CONFIG.AI_MAX_CANDIDATE
        CONFIG.AI_CACHE_DIR = config:get_string("ai_predict/cache_dir") or ""
        CONFIG.AI_MODE = config:get_string("ai_predict/mode") or CONFIG.AI_MODE
        CONFIG.AI_PROTOCOL = config:get_string("ai_predict/protocol") or CONFIG.AI_PROTOCOL
        local auto_trigger = config:get_bool("ai_predict/auto_trigger")
        if auto_trigger ~= nil then CONFIG.AI_AUTO_TRIGGER = auto_trigger end
        CONFIG.AI_TRIGGER_KEY = config:get_string("ai_predict/trigger_key") or CONFIG.AI_TRIGGER_KEY
        CONFIG.AI_MANUAL_WAIT_MS = config:get_int("ai_predict/manual_wait_ms") or CONFIG.AI_MANUAL_WAIT_MS
        CONFIG.AI_INPUT_SCHEME = config:get_string("ai_predict/input_scheme") or CONFIG.AI_INPUT_SCHEME
        CONFIG.AI_COMMENT = config:get_string("ai_predict/comment") or CONFIG.AI_COMMENT
        local include_context = config:get_bool("ai_predict/include_context")
        if include_context ~= nil then CONFIG.AI_INCLUDE_CONTEXT = include_context end
        if CONFIG.AI_HELPER == "" then
            local home = os and os.getenv and os.getenv("HOME") or ""
            if home ~= "" then CONFIG.AI_HELPER = home .. "/.config/rime-ai-predict.py" end
        end
        local custom_node = config:get_item("user_predict/custom_classifiers")
        if custom_node then
            local custom_str = ""
            local list = config:get_list("user_predict/custom_classifiers")
            if list then
                for i = 0, list.size - 1 do
                    local val = list:get_value_at(i)
                    if val then 
                        custom_str = custom_str .. val:get_string() 
                    end
                end
            else
                custom_str = config:get_string("user_predict/custom_classifiers") or ""
            end
            build_classifier_lookup(custom_str)
        else
            build_classifier_lookup(default_classifiers)
        end
    end
end

-- 内存阻断模块：打断语境后洗白临时记忆链，防止长距离上下文穿透
local function reset_memory_chain(env, reason)
    for i = 1, #history do history[i] = nil end
    last_commit = ""
    last_commit_time = 0
    predict_count = 0
    is_predicting = false
    pending_cands = nil
    clear_ai_candidate()
    cancel_ai_prediction()
    clear_ai_manual_request()
    env.need_push = false
end

local _db_pool = {}
local function get_db(env)
    local config = env.engine.schema.config
    local db_name = config:get_string("user_predict/db_name") or "lua/predict"
    if not _db_pool[db_name] then _db_pool[db_name] = LevelDb(db_name) end
    local db = _db_pool[db_name]
    if db and not db:loaded() then db:open() end
    return db
end

-- 语境分割算法 (纯汉字白名单)
local function is_chinese_char(char)
    local cp = utf8 and utf8.codepoint(char) or 0
    if not cp or cp == 0 then return false end
    return (cp >= 0x4E00 and cp <= 0x9FFF)   -- Basic
        or (cp >= 0x3400 and cp <= 0x4DBF)  -- Ext A
        or (cp >= 0x20000 and cp <= 0x2A6DF) -- Ext B
        or (cp >= 0x2A700 and cp <= 0x2B73F) -- Ext C
        or (cp >= 0x2B740 and cp <= 0x2B81F) -- Ext D
        or (cp >= 0x2B820 and cp <= 0x2CEAF) -- Ext E
        or (cp >= 0x2CEB0 and cp <= 0x2EBEF) -- Ext F
        or (cp >= 0x30000 and cp <= 0x3134F) -- Ext G
        or (cp >= 0x31350 and cp <= 0x323AF) -- Ext H
        or (cp >= 0x2EBF0 and cp <= 0x2EE5F) -- Ext I
        or (cp >= 0xF900  and cp <= 0xFAFF)  -- Compatibility
        or (cp >= 0x2F800 and cp <= 0x2FA1F) -- Compatibility Supplement
        or (cp >= 0x2E80  and cp <= 0x2EFF)  -- Radicals Supplement
        or (cp >= 0x2F00  and cp <= 0x2FDF)  -- Kangxi Radicals
end

local function is_valid_commit_text(text)
    if not text or text == "" then return false end
    if is_tone_symbol(text) then return true end -- 特许白名单语气标点通行
    for c in string.gmatch(text, "[%z\1-\127\194-\244][\128-\191]*") do
        if not is_chinese_char(c) then return false end
    end
    return true
end

-- 分词聚集算法
local function get_utf8_chars(str)
    if not str or str == "" then return {} end
    if s_match(str, "^[a-zA-Z0-9]+$") or is_tone_symbol(str) then return { str } end
    local chars = {}
    if utf8 and utf8.codes then
        for _, c in utf8.codes(str) do
            insert(chars, utf8.char(c))
        end
    else
        for c in string.gmatch(str, "[%z\1-\127\194-\244][\128-\191]*") do
            insert(chars, c)
        end
    end
    return chars
end

-- 模糊查询降级参数 (现在统一供 1 和 P 使用)
local function get_suffix_lengths(len)
    if len >= 4 then return {4, 3, 2} 
    elseif len == 3 then return {3, 2}    
    elseif len == 2 then return {2}       
    elseif len == 1 then return {1} end
    return {}
end

-- 读取层预测核心
local function get_predictions(env, prev_commit)
    if not prev_commit or prev_commit == "" then return nil end
    local db = get_db(env)
    if not db then return nil end
    
    local cands = {}
    local seen = {}
    local scan_limit = CONFIG.SCAN_LIMIT 
    
    local function fetch_and_clean(query_key, multiplier)
        local da = db:query(query_key)
        if not da then return end
        local scan_count = 0
        local now = os_time()
        local prefix_cands = {} 
        
        for k, v in da:iter() do
            if scan_count >= scan_limit or not s_find(k, query_key, 1, true) then break end
            if s_sub(k, 1, 1) ~= "\1" then
                local word = s_sub(k, s_len(query_key) + 1)
                local c_str, ts_str = s_match(v, "^([^|]+)|?(.*)$")
                local count = tonumber(c_str) or 0
                local ts = tonumber(ts_str) or 0
                
                local is_p_gram = (s_sub(k, 1, 2) == "P\t")
                local limit = is_p_gram and CONFIG.P_EXPIRY_SECONDS or CONFIG.EXPIRY_SECONDS
                
                if ts == 0 then ts = now - limit - 1 end
                
                if (now - ts) > limit then
                    if db.erase then db:erase(k) else db:update(k, "") end
                else
                    if count > 0 then
                        local age_days = (now - ts) / 86400.0
                        local score = count * (CONFIG.DECAY_RATE ^ age_days) * multiplier
                        if score > 0.05 and word ~= "" then
                            insert(prefix_cands, { word = word, weight = score, db_key = k })
                        end
                    end
                end
            end
            scan_count = scan_count + 1
        end
        da = nil
        
        if #prefix_cands > 0 then
            sort(prefix_cands, function(a, b) return a.weight > b.weight end)
            for i, c in ipairs(prefix_cands) do
                if i <= CONFIG.MAX_MEMORY_BRANCHES then
                    if not seen[c.word] then insert(cands, c); seen[c.word] = true end
                else
                    db:update(c.db_key, "0|" .. tostring(now))
                end
            end
        end
    end

    -- S先读
    if #history >= 1 then fetch_and_clean("S\t" .. history[#history] .. "\t", 1000000) end

    -- 小于等于2先找上文组合查 2-Gram
    if #history >= 2 then 
        local u0 = history[#history - 1]
        local u1 = history[#history]
        local len_u0 = u0 and utf8_len(u0) or 0
        local len_u1 = u1 and utf8_len(u1) or 0
        
        -- 对齐写入时的条件：u1不超过4，且总和不超过5
        if len_u1 <= 4 and (len_u0 + len_u1) <= 5 then
            fetch_and_clean("2\t" .. u0 .. "\t" .. u1 .. "\t", 10000) 
        end
    end

    -- 查 1-Gram
    if #cands < CONFIG.MAX_CANDIDATES and #history >= 1 then 
        local u1 = history[#history]
        local chars = get_utf8_chars(u1)
        local len_u1 = #chars
        
        local max_len = math_min(len_u1, 4)
        local min_len = (len_u1 >= 2) and 2 or 1
        
        for l = max_len, min_len, -1 do
            local lookup_u1 = table.concat(chars, "", len_u1 - l + 1, len_u1)
            fetch_and_clean("1\t" .. lookup_u1 .. "\t", 100) 
            if #cands > 0 then break end
        end
    end

    -- 查不到再去拿 P 去匹配
    if #cands < CONFIG.MAX_CANDIDATES then
        local chars = get_utf8_chars(prev_commit)
        local lengths_to_query = get_suffix_lengths(#chars)
        for _, l in ipairs(lengths_to_query) do
            fetch_and_clean("P\t" .. table.concat(chars, "", #chars - l + 1, #chars) .. "\t", 1)
            if #cands > 0 then break end
        end
    end

    if #cands > 0 then
        sort(cands, function(a, b) return a.weight > b.weight end)
        return cands
    end
    return nil
end


-- 物理按键与前端通用的删除逻辑
local function remove_predict_candidate(env, word)
    local db = get_db(env)
    local exact_key = nil
    if pending_cands then
        for _, c in ipairs(pending_cands) do
            if c.word == word then exact_key = c.db_key; break end
        end
    end
    
    if exact_key then
        if db.erase then db:erase(exact_key) else db:update(exact_key, "") end
    end
    local chars = get_utf8_chars(last_commit)
    local lengths = get_suffix_lengths(#chars)
    for _, l in ipairs(lengths) do
        local p_key = "P\t" .. table.concat(chars, "", #chars - l + 1, #chars) .. "\t" .. word
        if db.erase then db:erase(p_key) else db:update(p_key, "") end
    end
end

local P = {}
function P.init(env)
    load_config(env) 
    env.is_t9 = false
    if wanxiang.get_input_method_type then
        env.is_t9 = (wanxiang.get_input_method_type(env) == "t9")
    end
    local db = get_db(env)
    local now = os_time()
    local CLEAN_INTERVAL = 259200  --3天
    
    local last_clean_str = db:fetch("\0last_clean_time")
    local last_clean_time = tonumber(last_clean_str) or 0

    if (now - last_clean_time) > CLEAN_INTERVAL then
        local deleted_count = 0
        for k, v in db:query(""):iter() do
            if s_sub(k, 1, 1) ~= "\1" and s_sub(k, 1, 1) ~= "\0" then
                local _, ts_str = s_match(v, "^([^|]+)|?(.*)$")
                local ts = tonumber(ts_str) or 0
                local is_p_gram = (s_sub(k, 1, 2) == "P\t")
                local limit = is_p_gram and CONFIG.P_EXPIRY_SECONDS or CONFIG.EXPIRY_SECONDS
                if ts == 0 then ts = now - limit - 1 end
                if (now - ts) > limit then
                    if db.erase then db:erase(k) else db:update(k, "") end
                    deleted_count = deleted_count + 1
                end
            end
        end
        db:update("\0last_clean_time", tostring(now))
        if deleted_count > 0 then
            log.info("【用户预测库自动维护】距上次清理已超3天，本次静默扫除 " .. deleted_count .. " 条过期记忆。")
        end
    end
    env.need_push = false 
    env.last_written_keys = {}
    env.just_committed = false
    
    env.commit_cb = function(ctx)
        shared_reverted_code = ""
        shared_max_input_code = ""
        local text = ctx:get_commit_text()
        local selected_ai_candidate = ai_candidate ~= nil and text == ai_candidate
        if not s_match(text, "^[0-9]+$") then
            is_after_number = false
        end
        if not is_valid_commit_text(text) then
            reset_memory_chain(env, "非纯汉字阻断")
            return
        end

        local current_time = (rime_api and rime_api.get_time_ms) and rime_api.get_time_ms() or (os_time() * 1000)
        if last_commit ~= "" and (current_time - last_commit_time) > CONFIG.CONTEXT_TIMEOUT_MS then
            reset_memory_chain(env, "输入超时") 
        end

        if not is_predicting then 
            is_predicting = true 
            predict_count = 1
        else
            predict_count = predict_count + 1
        end
        
        if predict_count > CONFIG.MAX_PREDICTIONS then
            is_predicting = false
            predict_count = 0
            pending_cands = nil
            clear_ai_candidate()
            cancel_ai_prediction()
            return
        end

        env.last_written_keys = {} 
        local function update_memory(key, is_tone)
            local val = db:fetch(key)
            local now = os_time()
            env.last_written_keys[key] = val or ""
            
            if not val or val == "" then
                db:update(key, "1|" .. tostring(now))
            else
                local c_str, ts_str = s_match(val, "^([^|]+)|?(.*)$")
                local count = tonumber(c_str) or 0
                local ts = tonumber(ts_str) or 0
                local age = now - ts
                
                if age > CONFIG.EXPIRY_SECONDS then
                    db:update(key, "1|" .. tostring(now))
                else
                    db:update(key, tostring(count + 1) .. "|" .. tostring(now))
                end
            end
        end

        current_time = (rime_api and rime_api.get_time_ms) and rime_api.get_time_ms() or (os_time() * 1000)
        
        local should_record = true
        local is_terminal_symbol = false 
        local text_chars = get_utf8_chars(text)
        local len_text = #text_chars

        -- 基础规则：单次上屏超过 4 个字不记录
        if len_text > 4 then should_record = false end
        
        -- 基础规则：标点与助词白名单隔离
        if should_record and is_tone_symbol(text) then
            local prev_chars = get_utf8_chars(last_commit)
            local last_char = prev_chars[#prev_chars] or "" 
            
            if not PARTICLE_WHITELIST[last_char] then
                should_record = false
                reset_memory_chain(env, "非助词接标点") 
            else
                is_terminal_symbol = true 
            end
        end

        -- 基础规则：防折返输入
        if should_record and last_commit == text then should_record = false end
        if should_record and #history >= 2 then
            if text == history[#history - 1] then
                should_record = false
                remove(history, #history)
                last_commit = history[#history] or ""
            end
        end

        -- 核心录入逻辑区
        if should_record then
            local text_is_tone = is_tone_symbol(text)

            -- 常规上文级联录入
            if last_commit ~= "" then
                local u1_chars = get_utf8_chars(last_commit)
                local len_u1 = #u1_chars
                
                -- P-Gram
                local lengths_to_learn = get_suffix_lengths(len_u1)
                for _, l in ipairs(lengths_to_learn) do
                    if l < len_u1 or len_u1 >= 4 then
                        update_memory("P\t" .. table.concat(u1_chars, "", len_u1 - l + 1, len_u1) .. "\t" .. text, text_is_tone)
                    end
                end
                
                -- 1-Gram
                if len_u1 <= 4 and #history >= 1 then 
                    update_memory("1\t" .. last_commit .. "\t" .. text, text_is_tone) 
                end
                
                -- 2-Gram
                if len_u1 <= 4 and #history >= 2 then
                    local u0 = history[#history - 1]
                    local len_u0 = u0 and #get_utf8_chars(u0) or 0
                    if (len_u0 + len_u1) <= 5 then
                        update_memory("2\t" .. u0 .. "\t" .. last_commit .. "\t" .. text, text_is_tone)
                    end
                end
            end
            -- 四字成语的 2+2 自我拆分学习
            if len_text == 4 then
                local part1 = text_chars[1] .. text_chars[2]
                local part2 = text_chars[3] .. text_chars[4]
                
                local is_known_prefix = false
                for _, prefix in ipairs({"1", "P"}) do
                    local query_key = prefix .. "\t" .. part1 .. "\t"
                    local da = db:query(query_key)
                    if da then
                        for k, _ in da:iter() do
                            if s_find(k, query_key, 1, true) then
                                is_known_prefix = true
                                break
                            end
                        end
                    end
                    if is_known_prefix then break end
                end
                if is_known_prefix then
                    update_memory("1\t" .. part1 .. "\t" .. part2, false)
                end
            end
        end
        
        -- 调用逻辑解耦
        if should_record then
            if is_terminal_symbol then
                reset_memory_chain(env, "终结符上屏完毕") 
            else
                insert(history, text)
                if #history > 2 then remove(history, 1) end
                last_commit = text
            end
        end

        -- AI 候选可能超过本地预测的四字学习上限。选中它时仍保留为下一次
        -- AI 联想的上下文，但不写入本地 user_predict 数据库。
        if selected_ai_candidate and not is_terminal_symbol and not should_record then
            if last_commit == text and #history > 0 then
                history[#history] = text
            else
                insert(history, text)
                if #history > 2 then remove(history, 1) end
            end
            last_commit = text
        end
        
        -- 事务入栈：把本次写库的记录推入回滚栈（最大保留 3 级）
        env.undo_stack = env.undo_stack or {}
        if next(env.last_written_keys) then
            insert(env.undo_stack, env.last_written_keys)
            if #env.undo_stack > 3 then remove(env.undo_stack, 1) end
        end

        last_commit_time = current_time
        env.last_action_time = current_time
        env.just_committed = true

        local local_prediction_enabled = ctx:get_option("prediction")
        local ai_prediction_enabled = ctx:get_option("ai_prediction")
        pending_cands = nil
        clear_ai_candidate()
        cancel_ai_prediction()

        -- postcommit 模式保留原来的“上屏后联想”。默认 precommit 模式会在
        -- 普通拼音段中结合当前输入异步生成候选。
        if ai_prediction_enabled and CONFIG.AI_AUTO_TRIGGER
            and CONFIG.AI_MODE == "postcommit"
            and should_record and not is_terminal_symbol then
            start_ai_prediction(build_ai_request_context(), "", "")
        end

        if predict_count <= CONFIG.MAX_PREDICTIONS and local_prediction_enabled then
            if CONFIG.ENABLE_POST_PREDICT or CONFIG.ENABLE_CONTEXT_REORDER then
                pending_cands = get_predictions(env, last_commit)
            end
        end

        if ai_candidate or pending_cands or ai_pending then
            if pending_cands and not CONFIG.ENABLE_POST_PREDICT then
                pending_cands = nil
            end
            if ai_candidate or pending_cands or ai_pending then
                env.need_push = true
            end
        else
            predict_count = 0
            is_predicting = false
        end
    end
    
    env.update_cb = function(ctx)
        local input = ctx.input or ""
        local ai_ready = false
        local ai_request_active = ai_manual_active
            or (ctx:get_option("ai_prediction") and CONFIG.AI_AUTO_TRIGGER)
        if ai_request_active then
            local expected_input = nil
            if CONFIG.AI_MODE == "precommit"
                and is_ai_precommit_input(input)
                and (ai_manual_active or CONFIG.AI_AUTO_TRIGGER) then
                expected_input = input
            end
            ai_ready = poll_ai_prediction(expected_input)
        end
        local should_refresh_ai = s_match(input, "^[›]+$")
            or (CONFIG.AI_MODE == "precommit"
                and is_ai_precommit_input(input)
                and (CONFIG.AI_AUTO_TRIGGER or ai_manual_input == input))
        if ai_ready and should_refresh_ai and not env.ai_refreshing then
            env.ai_refreshing = true
            if ctx.refresh_non_confirmed_composition then
                ctx:refresh_non_confirmed_composition()
            end
            env.ai_refreshing = false
        end
        if is_predicting and not s_find(input, PH_CHAR) and not env.need_push then
            reset_memory_chain(env, "外部清空输入框")
            ctx:clear()
        end
        if input == "/clean" then
            ctx:clear()
            local now = os_time()
            local deleted_count = 0
            for k, v in db:query(""):iter() do
                if s_sub(k, 1, 1) ~= "\1" and s_sub(k, 1, 1) ~= "\0" then
                    local _, ts_str = s_match(v, "^([^|]+)|?(.*)$")
                    local ts = tonumber(ts_str) or 0
                    local is_p_gram = (s_sub(k, 1, 2) == "P\t")
                    local limit = is_p_gram and CONFIG.P_EXPIRY_SECONDS or CONFIG.EXPIRY_SECONDS
                    
                    if ts == 0 then ts = now - limit - 1 end
                    
                    if (now - ts) > limit then
                        if db.erase then db:erase(k) else db:update(k, "") end
                        deleted_count = deleted_count + 1
                    end
                end
            end
            
            reset_memory_chain(env, "手动清理结束")
            -- 上屏提示信息，让用户知道清理了多少条垃圾
            env.engine:commit_text("【预测数据库清理完成：共清除 " .. deleted_count .. " 条过期记忆】")
            return
        end
        if input == "/outpredict" then
            ctx:clear()
            local sync_path = rime_api.get_user_data_dir() .. "/predict_export.txt"
            local f = io.open(sync_path, "w")
            if f then
                for k, v in db:query(""):iter() do
                    if s_sub(k, 1, 1) ~= "\1" and s_sub(k, 1, 1) ~= "\0" then
                        f:write(k .. "\t" .. v .. "\n")
                    end
                end
                f:close()
            end
            reset_memory_chain(env, "导出结束")
            return
        end

        if input == "/inpredict" then
            ctx:clear()
            local sync_path = rime_api.get_user_data_dir() .. "/predict_import.txt"
            local f = io.open(sync_path, "r")
            if f then
                for line in f:lines() do
                    local k, v = s_match(line, "^(.*)\t([^\t]+)$")
                    if k and v then
                        local old_v = db:fetch(k)
                        if old_v and old_v ~= "" then
                            local _, old_ts = s_match(old_v, "^([^|]+)|?(.*)$")
                            local _, new_ts = s_match(v, "^([^|]+)|?(.*)$")
                            local o_ts = tonumber(old_ts) or 0
                            local n_ts = tonumber(new_ts) or 0
                            
                            if n_ts > o_ts then db:update(k, v) end
                        else
                            db:update(k, v)
                        end
                    end
                end
                f:close()
            end
            reset_memory_chain(env, "导入结束")
            return
        end

        local expected_ph = string.rep(PH_CHAR, predict_count)
        local expected_len = string.len(expected_ph)

        if env.need_push and input == "" then
            env.need_push = false
            ctx:push_input(expected_ph)
            ctx.caret_pos = expected_len
            return
        end
        
        if s_find(input, PH_CHAR) then
            if input ~= expected_ph then
                local clean_text = string.gsub(input, PH_CHAR, "")
                ctx:clear()
                predict_count = 0
                is_predicting = false
                pending_cands = nil
                clear_ai_candidate()
                cancel_ai_prediction()
                if clean_text ~= "" then ctx:push_input(clean_text) end
                return
            else
                if ctx.caret_pos < expected_len then 
                    ctx:clear()
                    predict_count = 0
                    is_predicting = false
                    pending_cands = nil
                    clear_ai_candidate()
                    cancel_ai_prediction()
                    return 
                end
            end
        end
    end

    env.delete_cb = function(ctx)
        local comp = ctx.composition
        if not comp or comp:empty() then return end
        
        local seg = comp:back()
        local idx = seg.selected_index
        local cand = seg:get_candidate_at(idx)
        
        if cand and (cand.type == "predict" or cand.type == "ai_predict") then
            if cand.type == "predict" then
                remove_predict_candidate(env, cand.text)
            end
            ctx:clear()
            -- 考虑到此时前端已经自行操作 UI 销毁了词汇，为保持一致打断记忆链
            reset_memory_chain(env, "前端主动销毁词条")
        end
    end

    env.commit_connection = env.engine.context.commit_notifier:connect(env.commit_cb)
    env.update_connection = env.engine.context.update_notifier:connect(env.update_cb)
    env.delete_connection = env.engine.context.delete_notifier:connect(env.delete_cb)
end

local function is_ai_trigger_key(repr)
    if not repr then return false end
    local configured = CONFIG.AI_TRIGGER_KEY or "Control+i"
    return repr == configured
        or repr == configured:gsub("i", "I")
        or repr == "Control+i"
        or repr == "Control+I"
end

local function wait_for_manual_ai(ctx, input)
    local wait_ms = math_max(CONFIG.AI_MANUAL_WAIT_MS or 0, 0)
    local deadline = current_time_ms() + wait_ms
    while ai_pending and current_time_ms() < deadline do
        if poll_ai_prediction(input) then break end
        if os and os.execute then
            os.execute("sleep 0.02 >/dev/null 2>&1")
        else
            break
        end
    end
    if ai_candidate and ctx.refresh_non_confirmed_composition then
        ctx:refresh_non_confirmed_composition()
    end
end

local function begin_manual_ai_request(ctx)
    if CONFIG.AI_MODE ~= "precommit"
        or not ctx:is_composing()
        or not is_ai_precommit_input(ctx.input) then
        return false
    end

    local composition = ctx.composition
    local seg = composition and composition:back()
    if not seg then return false end

    clear_ai_candidate()
    cancel_ai_prediction()
    ai_manual_active = true
    ai_manual_input = ctx.input
    -- 手动转写只依赖输入码和可选上文，本地候选不参与请求或缓存。
    start_ai_prediction(build_ai_request_context(), ai_manual_input)
    wait_for_manual_ai(ctx, ai_manual_input)
    return true
end

function P.func(key, env)
    local ctx = env.engine.context
    local input = ctx.input
    if not input then return 2 end
    if key:release() then return 2 end
    local repr = key:repr()

    if is_ai_trigger_key(repr) and begin_manual_ai_request(ctx) then
        return 1
    end

    if repr == "BackSpace" then
        if not shared_is_backspacing and ctx:is_composing() then
            local current_input = ctx.input or ""
            if current_input ~= "" then
                if shared_reverted_code == current_input then
                    shared_reverted_code = "" 
                else
                    shared_reverted_code = current_input
                end
            end
        end
        shared_is_backspacing = true
    elseif not s_find(repr, "Shift", 1, true) and not s_find(repr, "Control", 1, true) and not s_find(repr, "Alt", 1, true) then
        shared_is_backspacing = false
    end

    if env.just_committed and repr ~= "BackSpace" and not s_find(repr, "Shift", 1, true) and not s_find(repr, "Control", 1, true) and not s_find(repr, "Alt", 1, true) then
        env.just_committed = false
    end
    
    if repr == "BackSpace" then
        local current_time = (rime_api and rime_api.get_time_ms) and rime_api.get_time_ms() or (os_time() * 1000)
        local is_safe_to_undo = (not ctx:is_composing() or is_predicting)
        
        if is_safe_to_undo and env.undo_stack and #env.undo_stack > 0 then
            -- 延时策略：如果在规定时间内连按退格
            if (current_time - (env.last_action_time or 0)) <= CONFIG.CONTEXT_TIMEOUT_MS then
                local keys_to_undo = remove(env.undo_stack)
                local db = get_db(env)
                for k, v in pairs(keys_to_undo) do
                    if v == "" then 
                        if db.erase then db:erase(k) else db:update(k, "") end
                    else 
                        db:update(k, v) 
                    end
                end
                env.last_action_time = current_time
            else
                env.undo_stack = {}
            end
        end
        env.just_committed = false
        if is_predicting then
            ctx:clear()
            reset_memory_chain(env, "退格强清联想")
            return 1 
        end
    end
    
    if is_predicting then
        local is_alt_key = (repr == "Tab" or repr == "Alt" or repr == "Alt_L" or repr == "Alt_R")

        -- 根据选词范围分流数字键
        if s_match(repr, "^[0-9]$") or s_match(repr, "^KP_[0-9]$") then
            -- 九宫格(T9): 数字键是音节编码, 续写时放行给 speller 起新音节。
            if env.is_t9 then
                env.engine.context:clear()
                if reset_memory_chain then
                    reset_memory_chain(env, "T9数字放行起音节")
                end
                return 2
            end
            local digit = s_match(repr, "%d")
            local d = tonumber(digit)
            if d == 0 then d = 10 end
            local config = env.engine.schema.config
            local page_size = config:get_int("menu/page_size")
            
            local ctx = env.engine.context
            local comp = ctx.composition
            local seg = (comp and not comp:empty()) and comp:back() or nil
            
            local is_valid_candidate = false
            
            if seg then
                local current_page = math.floor(seg.selected_index / page_size)
                local target_index = current_page * page_size + (d - 1)
                if seg:get_candidate_at(target_index) then
                    is_valid_candidate = true
                end
            end
            if d > page_size or not is_valid_candidate then
                ctx:clear()
                if reset_memory_chain then
                    reset_memory_chain(env, "非选词数字打断联想并上屏")
                end
                env.engine:commit_text(digit)
                return 1
            else
                return 2
            end
        end

        if CONFIG.ENABLE_PREDICT_SPACE then
            -- enable_predict_space: true
            if key.keycode == 0x20 then
                local current_input = ctx.input or ""
                local is_predict_placeholder = (current_input ~= "") and s_find(current_input, "^" .. PH_CHAR .. "+$")

                if is_predicting and is_predict_placeholder then
                    ctx:clear()
                    reset_memory_chain(env, "空格打断联想并上屏")
                    env.engine:commit_text(" ")
                    return 1
                else
                    return 2 -- 放行空格，让原生处理
                end
            elseif is_alt_key then
                ctx:clear()
                reset_memory_chain(env, "替身键打断联想")
                return 1
            end
        else
            -- enable_predict_space: false
            if is_alt_key then
                ctx:clear()
                reset_memory_chain(env, "替身键打断联想并上屏空格")
                env.engine:commit_text(" ")
                return 1
            end
        end
        
        if repr == "Return" then
            ctx:clear()
            reset_memory_chain(env, "回车键打断预测并输入回车") 
            return 2
        end
    end

    if not ctx:is_composing() then
        if s_match(repr, "^[0-9]$") or s_match(repr, "^KP_[0-9]$") then
            is_after_number = true
        elseif repr == "BackSpace" then
            is_after_number = false
        end
        if repr == "Return" or repr == "KP_Enter" or key.keycode == 0x20 then
            reset_memory_chain(env, "非输入状态排版打断")
            return 2 
        end
        local symbol_map = { ["?"] = "？", ["!"] = "！", [","] = "，", ["."] = "。" }
        if symbol_map[repr] then
            env.engine:commit_text(symbol_map[repr])
            return 1
        end
    end

    if ctx:has_menu() and (s_find(repr, "Shift") or s_find(repr, "Control")) and (s_find(repr, "Delete") or s_find(repr, "BackSpace")) then
        local cand = ctx:get_selected_candidate()
        if cand and cand.type == "predict" then
            remove_predict_candidate(env, cand.text)
            ctx:clear()
            reset_memory_chain(env, "物理按键销毁词条")
            return 1 
        end
    end
    return 2 
end

function P.fini(env)
    if env.commit_connection then env.commit_connection:disconnect(); env.commit_connection = nil end
    if env.update_connection then env.update_connection:disconnect(); env.update_connection = nil end
    if env.delete_connection then env.delete_connection:disconnect(); env.delete_connection = nil end
end

local T = {}
function T.init(env)
    load_config(env) 
    get_db(env)
end

function T.func(input, seg, env)
    local local_enabled = env.engine.context:get_option("prediction") and CONFIG.ENABLE_POST_PREDICT
    local ai_enabled = env.engine.context:get_option("ai_prediction")
    if not local_enabled and not ai_enabled and not ai_manual_active then return end

    local manual_precommit = ai_manual_active
        and ai_manual_input == input
        and CONFIG.AI_MODE == "precommit"
        and is_ai_precommit_input(input)
    local auto_precommit = ai_enabled
        and CONFIG.AI_AUTO_TRIGGER
        and CONFIG.AI_MODE == "precommit"
        and is_ai_precommit_input(input)

    if ai_manual_active and not manual_precommit then
        clear_ai_candidate()
        cancel_ai_prediction()
        clear_ai_manual_request()
    end

    -- Ctrl+I 已在处理按键时发起请求，刷新菜单时只读取结果。
    if auto_precommit and not manual_precommit then
        local candidates = CONFIG.AI_PROTOCOL == "chat" and collect_segment_candidates(seg) or ""
        start_ai_prediction(build_ai_request_context(), input, candidates)
    end
    if auto_precommit or manual_precommit then
        poll_ai_prediction(input)
    end

    if s_match(input, "^[›]+$") then
        if (ai_manual_active or (ai_enabled and CONFIG.AI_AUTO_TRIGGER)) and ai_candidate then
            yield(Candidate("ai_predict", seg.start, seg._end, ai_candidate, CONFIG.AI_COMMENT))
        end
        if local_enabled and pending_cands then
            local local_count = 0
            for _, c in ipairs(pending_cands) do
                if local_count >= CONFIG.MAX_CANDIDATES then break end
                if not ai_enabled or not ai_candidate or c.word ~= ai_candidate then
                    local cand = Candidate("predict", seg.start, seg._end, c.word, "")
                    yield(cand)
                    local_count = local_count + 1
                end
            end
        end
    elseif (auto_precommit or manual_precommit) and ai_candidate then
        yield(Candidate("ai_predict", seg.start, seg._end, ai_candidate, CONFIG.AI_COMMENT))
    end
end

function T.fini(env) end

-- Filter (F): 负责输入生命周期内的极速实时调频
local F = {}

local f_last_commit = ""
local f_reorder_map = nil
local shared_boosted = {}
local shared_normal = {}
local boosted_obj_pool = {}
local boosted_pool_idx = 0

function F.init(env) end

local function stable_sort(a, b)
    if a.rank == b.rank then return a.index < b.index end
    return a.rank < b.rank
end

local function flush_yield(b_list, b_cnt, n_list, n_cnt, fallback)
    if not fallback then
        for i = 1, b_cnt do yield(b_list[i].cand) end
        for i = 1, n_cnt do yield(n_list[i]) end
    else
        if b_cnt >= 2 then
            yield(b_list[2].cand); yield(b_list[1].cand)
            for i = 3, b_cnt do yield(b_list[i].cand) end
            for i = 1, n_cnt do yield(n_list[i]) end
        elseif b_cnt == 1 and n_cnt >= 1 then
            yield(n_list[1]); yield(b_list[1].cand)
            for i = 2, n_cnt do yield(n_list[i]) end
        elseif b_cnt == 0 and n_cnt >= 2 then
            yield(n_list[2]); yield(n_list[1])
            for i = 3, n_cnt do yield(n_list[i]) end
        else
            if b_cnt == 1 then yield(b_list[1].cand) end
            if n_cnt == 1 then yield(n_list[1]) end
        end
    end
end

function F.func(input, env)
    local ctx = env.engine.context
    
    if not ctx:get_option("prediction") or s_match(ctx.input or "", "^[›]+$") then
        for cand in input:iter() do yield(cand) end
        return
    end

    if not CONFIG.ENABLE_CONTEXT_REORDER and not CONFIG.ENABLE_FALLBACK_REORDER then
        for cand in input:iter() do yield(cand) end
        return
    end

    if f_last_commit ~= last_commit then
        f_last_commit = last_commit
        f_reorder_map = nil
        
        local is_context_valid = false
        local u1_len = utf8_len(last_commit) or 0
        
        if #history >= 2 then
            local u0_len = utf8_len(history[#history - 1]) or 0
            if (u0_len + u1_len) >= 3 then
                is_context_valid = true
            end
        else
            if u1_len >= 2 then
                is_context_valid = true
            end
        end

        if is_context_valid and CONFIG.ENABLE_CONTEXT_REORDER then
            local preds = pending_cands or get_predictions(env, last_commit)
            if preds then
                f_reorder_map = {}
                for rank, p in ipairs(preds) do
                    f_reorder_map[p.word] = rank
                end
            end
        end
    end

    local do_reorder = f_reorder_map and next(f_reorder_map)
    local do_classifier = is_after_number and CLASSIFIER_LOOKUP and next(CLASSIFIER_LOOKUP)
    
    local current_input = ctx.input or ""
    local do_fallback = CONFIG.ENABLE_FALLBACK_REORDER and current_input == shared_reverted_code and shared_reverted_code ~= ""

    if do_fallback then
        do_reorder = false
        do_classifier = false
    end
    
    if (not do_reorder and not do_classifier and not do_fallback) or current_input == "" then
        for cand in input:iter() do yield(cand) end
        return
    end

    -- 极速旁路通道 (0 运算，0 分配，专供回头码使用)
    if do_fallback then
        local idx = 0
        local c1 = nil
        for cand in input:iter() do
            idx = idx + 1
            if idx == 1 then
                c1 = cand
            elseif idx == 2 then
                local is_cand_valid = cand.type ~= "raw" and cand.type ~= "english" and not s_find(cand.text or "", "^[a-zA-Z]+$")
                if c1.type ~= "sentence" and is_cand_valid and c1._end == cand._end then
                    yield(cand)
                    yield(c1)
                else
                    yield(c1)
                    yield(cand)
                end
            else
                yield(cand)
            end
        end
        if idx == 1 and c1 then yield(c1) end
        return
    end

    boosted_pool_idx = 0
    local b_cnt = 0
    local n_cnt = 0
    
    local count = 0
    local max_scan = 20
    local target_len = 0
    local target_end = 0

    for cand in input:iter() do
        count = count + 1
        local text = cand.text or ""
        local current_len = utf8_len(text) or 0
        
        if count == 1 then 
            target_len = current_len 
            target_end = cand._end
            if cand.type == "sentence" then
                do_fallback = false
            end
        end
        
        local length_mismatch_stop = false
        if cand._end ~= target_end then
            length_mismatch_stop = true
        end

        if do_classifier then
            if count > 1 and current_len < target_len then length_mismatch_stop = true end
        else
            if count > 1 and current_len ~= target_len then length_mismatch_stop = true end
        end

        if cand.type == "raw" or cand.type == "english" or s_find(text, "^[a-zA-Z]+$") or length_mismatch_stop or count > max_scan then
            for i = b_cnt + 1, #shared_boosted do shared_boosted[i] = nil end
            for i = n_cnt + 1, #shared_normal do shared_normal[i] = nil end
            sort(shared_boosted, stable_sort)
            flush_yield(shared_boosted, b_cnt, shared_normal, n_cnt, do_fallback)
            yield(cand)
            for rest_cand in input:iter() do yield(rest_cand) end
            return
        end

        -- 分类与排名逻辑
        local rank = f_reorder_map and f_reorder_map[text]
        local is_classifier = do_classifier and CLASSIFIER_LOOKUP[text]
        
        if (rank or is_classifier) and current_len == target_len then
            local final_rank = rank or 0
            if is_classifier then final_rank = -1 end 
            boosted_pool_idx = boosted_pool_idx + 1
            if not boosted_obj_pool[boosted_pool_idx] then
                boosted_obj_pool[boosted_pool_idx] = {}
            end
            local b_obj = boosted_obj_pool[boosted_pool_idx]
            b_obj.cand = cand
            b_obj.rank = final_rank
            b_obj.index = count
            b_cnt = b_cnt + 1
            shared_boosted[b_cnt] = b_obj
        else
            n_cnt = n_cnt + 1
            shared_normal[n_cnt] = cand
        end
    end

    for i = b_cnt + 1, #shared_boosted do shared_boosted[i] = nil end
    for i = n_cnt + 1, #shared_normal do shared_normal[i] = nil end
    
    sort(shared_boosted, stable_sort)
    flush_yield(shared_boosted, b_cnt, shared_normal, n_cnt, do_fallback)
end

function F.fini(env) end

-- AI 前置候选排序器。它放在现有调频 filter 之后，确保 AI 候选在普通菜单中置顶，
-- 同时保留 script_translator 和 user_predict 产生的其他候选。
local A = {}

function A.init(env)
    load_config(env)
end

-- 只校验完整的小鹤双拼。用当前方案的反查表和拼写规则，允许多音字和 ü 的两种按法。
local function ai_reading_mismatch(env, text)
    local code = ai_manual_input
    if CONFIG.AI_INPUT_SCHEME ~= "xiaohe" or not s_match(code, "^[a-z]+$") or #code % 2 ~= 0 then
        return false
    end
    if utf8_len(text) * 2 ~= #code then return true end
    if not ReverseLookup or not Projection or not utf8 or not utf8.codes then return false end
    if not env.ai_spelling then
        local config = env.engine.schema.config
        local rules = config:get_list("speller/algebra")
        local dict = config:get_string("translator/dictionary")
        local spelling = Projection()
        if not rules or not dict or not spelling:load(rules) then return false end
        env.ai_readings = ReverseLookup(dict)
        if not env.ai_readings then return false end
        env.ai_spelling = spelling
    end

    local offset = 1
    for _, cp in utf8.codes(text) do
        local pair = s_sub(code, offset, offset + 1):gsub("^([jqxy])v", "%1u")
        local readings = env.ai_readings:lookup(utf8.char(cp)) or ""
        local matched = false
        for reading in readings:gmatch("%S+") do
            if env.ai_spelling:apply(reading, true):gsub("^([jqxy])v", "%1u") == pair then
                matched = true
                break
            end
        end
        if readings ~= "" and not matched then return true end
        offset = offset + 2
    end
    return false
end

local function prepare_ai_candidate(cand, original, env)
    local target = cand
    if cand.get_genuine then
        local ok, genuine = pcall(function() return cand:get_genuine() end)
        if ok and genuine then target = genuine end
    end
    if original and original.start == cand.start and original._end == cand._end then
        target.preedit = original.preedit
    end
    local mismatch = ai_manual_active and ai_reading_mismatch(env, cand.text)
    target.comment = CONFIG.AI_COMMENT .. (mismatch and " · 读音不符" or "")
end

function A.func(input, env)
    if CONFIG.AI_MODE ~= "precommit" or not ai_candidate then
        for cand in input:iter() do yield(cand) end
        return
    end

    -- 先输出真正的 AI 候选。即使原菜单有同文的短词，也要保留 AI 的完整编码范围。
    local seen, originals = {}, {}
    for cand in input:iter() do
        if cand.type == "ai_predict" then
            if not seen[cand.text] then
                prepare_ai_candidate(cand, originals[1], env)
                seen[cand.text] = true
                yield(cand)
            end
        else
            insert(originals, cand)
        end
    end

    for _, cand in ipairs(originals) do
        if not seen[cand.text] then
            seen[cand.text] = true
            yield(cand)
        end
    end
end

function A.fini(env) end

return { P = P, T = T, F = F, A = A }
