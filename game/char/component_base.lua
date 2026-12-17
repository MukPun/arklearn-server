-- user 组件基类

local ComponentBase = {}
ComponentBase.__index = ComponentBase


-- 获取用于存盘数据
function ComponentBase:get_persistent_table()
    return {}
end

-- 从数据库加载数据
function ComponentBase:apply_data(data)
end

-- 组件销毁逻辑
function ComponentBase:on_destory(user_obj)
    
end

-- 登出时执行的逻辑
function ComponentBase:on_logout(user_obj)
    
end

return ComponentBase
