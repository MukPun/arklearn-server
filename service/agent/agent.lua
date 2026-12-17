-- Agent 服务：玩家在服务端的代理
local skynet = require "skynet"
local const = require "const"
local sprotoloader = require "sprotoloader"
local dispatcher = require "dispatcher"
local logger = require "log"
local User = require "game.char.user"
local socket = require "skynet.socket"
local c2s_sproto
local host
local request


skynet.register_protocol { -- 注册client类型消息的处理方式
	name = "client",
	id = skynet.PTYPE_CLIENT,
	unpack = skynet.tostring,
}

local function log(fmt, ...)
    logger.format("[Agent]" .. fmt, ...)
end

-- Agent类
local Agent = {}
Agent.__index = Agent
Agent.CMD = {}

function Agent.new()
    local obj = {}
    obj.gate = nil              -- gate 服务句柄
    obj.socketFd = nil          -- socket 唯一id
    obj.uid = nil
    obj.subid = nil             -- 登录服分配的唯一id
    obj.user = nil              -- User 对象(加载/持久化玩家数据)
    obj.state = const.loginState.LOGIN_STATE_NONE      -- Agent 状态 未登录、登录中、登录成功、登录失败
    obj.dispatcher = nil        -- 协议分发
    obj.client_fd = nil         -- 客户端fd, 用于发送协议给客户端
    return setmetatable(obj, Agent)
end

function Agent:get_user()
    return self.user
end

function Agent:set_state(state)
    self.state = state
end

-- Agent初始化入口
function Agent:start(source, uid, subid, secret, mgr_addr, client_fd)
    skynet.error(source, uid, subid, secret, mgr_addr)
    self.gate = source
    self.uid = uid
    self.subid = subid
    self.mgr_addr = mgr_addr
    self.client_fd = client_fd
    self:set_state(const.loginState.LOGIN_STATE_LOGINING)
    log("uid:%s, subid:%s", uid, subid)

    -- 加载玩家数据(userObj 接管持久化:从 entities collection 拉,set/get 全部走 self.user)
    self.user = User.new(self.uid)
    self.user:set_session({
        send = function (name, args, session)
            self:send_request(name, args, session)
        end,
        on_logout = function (msg)
            self:on_user_logout(msg)
        end
})
    local load_ok, err = self.user:load()
    if not load_ok then
        -- 数据加载失败, 则拒绝登录, 避免污染数据
        self:set_state(const.loginState.LOGIN_STATE_LOGIN_FAIL)
        error("user load error! reason: " .. tostring(err))
    end

    -- 加载协议
	c2s_sproto = sprotoloader.load(1)
    host = c2s_sproto:host("package")                 -- 用于解包 c2s的协议
    request = host:attach(sprotoloader.load(2))       -- 用于s2c主动发送协议时,打包数据
    self.dispatcher_obj = dispatcher.new(c2s_sproto)
    self.dispatcher_obj:register_all_handlers()
    self:set_state(const.loginState.LOGIN_STATE_LOGIN_SUCCESS)
    return true
end

-- 玩家登出逻辑 通常由外部服务调用
function Agent:logout(msg)
    log("Agent:logout msg=%s, uid=%s", msg, self.uid)
    local logout_msg = msg or "玩家登出"
    self:set_state(const.loginState.LOGIN_STATE_LOGINING_OUT)
    self.user:kick_out(logout_msg)
    return true
end

-- user 完成登出流程后回调 
function Agent:on_user_logout(msg)
    log("on_user_logout msg=%s, uid=%s", msg, self.uid)
    self:set_state(const.loginState.LOGIN_STATE_NONE)
    -- 通知 agent_mgr 注销
    self.user = nil
    skynet.call(self.mgr_addr, "lua", "on_user_logout", self.uid, self.subid)
    -- 销毁Agent服务
    skynet.exit()
end

function Agent:query_player_data(uid)
    if uid ~= self.uid then
        return nil
    end
    if not (self.user and self.user:is_loaded()) then
        return nil
    end
    -- 从 userObj 读数据拼装成 PlayerData 形状
    return self.user:get_safe_data()
end

function Agent:handle_game_message(cmd, ...)
    local f = self[cmd] or self.CMD[cmd]
    if f then
        return f(...)
    end
    return {error_code = 1003, message = "unknown command"}
end

-- 由login 通过 gate 调用 通常是登录阶段发现顶号时进行处理
-- @param uid 角色唯一 ID
function Agent:kick_handler(uid, msg)
    msg = msg or "其他服务服请求 角色下线"
    if self.user and self.user:is_loaded() then
        self.user:kick_out(msg)
    end
    -- 由于登录成功后user.agent就会由agent切换到manager, 所以gate通知不到agent_mgr，需要agent通知
    -- 通知 Agent Mgr
    skynet.call(self.mgr_addr, "lua", "kick_handler", self.uid)
    return true
end



function Agent:client_dispatch(msg)
    -- 客户端请求处理
    log("client_dispatch msg=%s", msg)
    -- host:dispatch 返回 (type, name, args, gen_response, ud)
    --   type = "REQUEST" / "RESPONSE"
    --   name = 协议名(REQUEST 时是协议名,RESPONSE 时是 nil)
    --   args = 解码后的 table(REQUEST 时是请求参数,RESPONSE 时是响应数据)
    --   gen_response = 编码 RESPONSE 的 closure(REQUEST 时)
    --   ud = 用户数据
    if self.state ~= const.loginState.LOGIN_STATE_LOGIN_SUCCESS then
        -- 未登录 or 登出中 都拦截协议
        skynet.ignoreret()
        return
    end

    local _, protoname, args, gen_response = host:dispatch(msg)
    if not protoname then
        skynet.ignoreret()
        return
    end
    local handler = self.dispatcher_obj:get_handler_by_name(protoname)
    if not handler then
        skynet.error("Agent:client_dispatch no handler for:", protoname)
        skynet.ignoreret()
        return
    end
    -- 注入 self.user 作为 user_info(handler 签名约定为 function(user, args))
    local ok, response = pcall(handler, self.user, args)
    if not ok then
        skynet.error("Agent:client_dispatch handler error name=", protoname, " err=", response)
        skynet.ignoreret()
        return
    end
    -- RESPONSE 编码 + 回包
    if gen_response then
        local enc_ok, resp_pkg = pcall(gen_response, response)
        if enc_ok and type(resp_pkg) == "string" then
            skynet.ret(resp_pkg)
        else
            skynet.error("Agent:client_dispatch encode failed name=", protoname, " err=", resp_pkg)
            skynet.ignoreret()
        end
    else
        skynet.ignoreret()
    end
end


local function send_package(client_fd, pack)
	local package = string.pack(">s2", pack)
	socket.write(client_fd, package)
end

-- 发送协议给客户端
function Agent:send_request(name, args, session)
    local pack = request(name, args, session)
    send_package(self.client_fd, pack)
end


function Agent.CMD:start(source, uid, sid, secret, mgr_addr)
    return self:start(source, uid, sid, secret, mgr_addr)
end

-- call bay gate (when socket disconnect)
function Agent.CMD:disconnect(uid)
    log("agent afk")
    self:logout("客户端通断链")
    return true
end

-- call bay gate (when 顶号)
function Agent.CMD:kick_handler(uid)
   self:logout("外部服务调用踢玩家下线")
    return true
end


local agentObj = Agent.new()

skynet.start(function()
    skynet.dispatch("lua", function(session, source, cmd, ...)
        skynet.error("call agent session", session, cmd)
        local f = agentObj.CMD[cmd]
        if f then
            if session > 0 then
                skynet.ret(skynet.pack(f(agentObj, ...)))
            else
                f(agentObj, ...)
            end
        end
    end)
    skynet.dispatch("client", function (_, _, msg)
        agentObj:client_dispatch(msg)
    end)
end)