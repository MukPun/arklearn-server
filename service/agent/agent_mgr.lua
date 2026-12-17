-- Agent Manager：管理 Agent 的创建和销毁（OOP 模式）
require "skynet.manager"
-- 单一映射表：uid 登录前代表 fd，登录后代表角色唯一 ID
local skynet = require "skynet"
local logger = require "log"

local function log(fmt, ...)
	logger.format("[Agent Mgr] " .. fmt, ...)
end

-- AgentManager 类
local AgentManager = {}
AgentManager.__index = AgentManager
AgentManager.CMD = {}

function AgentManager.new()
    local obj = {}
    obj.agents = {}  -- {[uid] = {agent, fd, gate, uid_type, ...}}
    return setmetatable(obj, AgentManager)
end


-- 登录服处理完登录后,通过gate服调用
-- @param source 登录服句柄
-- @param uid 角色唯一 ID
-- @param subid 
-- @param secret 登录服分配的 secret
function AgentManager.CMD:login(source, uid, subid, secret, fd)
    -- 尝试分配Agent
    -- 初始化Agent
    -- 待Agent初始化完成后添加到Agent列表，把结果返回给gate
    log("in login:%s", source)
    local agent = self:create_agent(source, uid, subid, secret, fd)
    log("login: agent is :%s", agent)
    return true, "Allocation agent success", agent
end

-- 由login 通过 gate 调用 通常是登录阶段发现顶号时进行处理
-- @param uid 角色唯一 ID
function AgentManager.CMD:kick_handler(source, uid)
    log("in logout, uid: %s", uid)
    if self.agents[uid] then
        self:remove_agent(uid)
    end
    return true
end

-- call bay gate (when socket disconnect)
function AgentManager.CMD:disconnect(source, uid)
    log("in logout, uid: %s", uid)
    if self.agents[uid] then
        self:remove_agent(uid)
    end
    return true
end

-- user 发起登出, 需要逐层清除账号输出
function AgentManager.CMD:on_user_logout(source, uid, subid)
    log("in on_user_logout uid:%s", uid)
    if  not self.agents[uid] then
        return
    end
    local gate = self.agents[uid]["gate"]
    log("in on_user_logout3 uid:%s, gate=%s", uid, gate)
    self:remove_agent(uid)
    skynet.call(gate, "lua", "logout", uid, subid)
end

-- 登录成功后创建 Agent
function AgentManager:create_agent(source, uid, subid, secret, fd)
    -- 踢掉旧 Agent（如果存在）
    if self.agents[uid] then
        self:remove_agent(uid)
    end

    -- 创建新 Agent
    local agent_service = skynet.newservice("agent/agent")
    skynet.call(agent_service, "lua", "start", source, uid, subid, secret, skynet.self(), fd)

    self.agents[uid] = {
        agent = agent_service,      -- 创建的Agent 服务句柄 TODO: 后续考虑用agent池优化
        gate = source,              -- 所属的gate 服务句柄
        subid = subid,
    }
    log("in create_agent uid:%s", uid)
    return agent_service
end

-- 获取指定 uid 的 信息
function AgentManager:get_agent(uid)
    return self.agents[uid]
end

-- 移除Agent
function AgentManager:remove_agent(uid)
    log("in remove_agent uid:%s", uid)
    self.agents[uid] = nil
end

function AgentManager:list_online_players()
    local online = {}
    for uid, data in pairs(self.agents) do
        table.insert(online, uid)
    end
    return online
end

-- Skynet 入口
local manager = AgentManager.new()

skynet.start(function()

    skynet.dispatch("lua", function(session, source, cmd, ...)
        local f = manager.CMD[cmd]
        if f then
            if session > 0 then
                skynet.ret(skynet.pack(f(manager, source, ...)))
            end
        end
    end)
    skynet.register(".AgentManager")
end)