local skynet = require "skynet"

local system_proto = {} 


-- 登录成功后,首次进行握手
-- 由于简化登录流程 没用选择角色的过程, 首次握手协议保留, 方便后续拓展
-- 角色数据又客户端握手成功后,通过query_player_data请求
function system_proto.handShake(user_obj)
    skynet.error("handshake success. uid=", user_obj:get_uid())
    return {result = 1}
end

-- 心跳协议,目前不知道做什么,就正常返回，告诉服务端正常即可。
-- TODO 超过一定时间没有发心跳协议,就走下线流程
function system_proto.heartBeat(user_obj)
    skynet.error("heartbeat uid=", user_obj:get_uid())
    user_obj:ping()
    return {result = 2}
end

return system_proto