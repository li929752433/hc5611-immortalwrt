'use strict';
'require view';
'require form';

return view.extend({
	render: function() {
		var m, s, o;

		m = new form.Map('easytier_mini', _('EasyTier Mini'),
			_('轻量级 EasyTier 组网客户端（官方 easytier-mini 静态编译版）。仅支持 TCP/UDP 隧道，默认同 AES-GCM 与官方完整版互通。保存并应用后自动重启服务。'));

		s = m.section(form.NamedSection, 'main', 'easytier', _('连接设置'));
		s.addremove = false;

		o = s.option(form.Flag, 'enabled', _('启用服务'));
		o.rmempty = false;
		o.default = '0';

		o = s.option(form.Value, 'network_name', _('网络名称 (Network Name)'));
		o.placeholder = 'my-easytier-net';
		o.rmempty = true;

		o = s.option(form.Value, 'network_secret', _('网络密码 (Network Secret)'));
		o.password = true;
		o.rmempty = true;

		o = s.option(form.Value, 'ipv4', _('本机虚拟 IPv4'));
		o.description = _('固定虚拟 IP（如 10.144.1.2）。留空且不勾选下方 DHCP 时由 EasyTier 自动分配。');
		o.placeholder = '10.144.1.2';
		o.rmempty = true;

		o = s.option(form.Flag, 'dhcp', _('使用 EasyTier DHCP 自动分配 IP'));
		o.rmempty = false;
		o.default = '0';

		o = s.option(form.DynamicList, 'peers', _('对端节点 (Peers)'),
			_('用于接入公共节点或自建中转服务器，例如 tcp://public.easytier.cn:11010'));
		o.placeholder = 'tcp://public.easytier.cn:11010';

		o = s.option(form.DynamicList, 'listeners', _('监听地址 (Listeners)'),
			_('可选。需要其他节点直连本机时开启，例如 udp://0.0.0.0:11010'));
		o.placeholder = 'udp://0.0.0.0:11010';
		o.rmempty = true;

		o = s.option(form.Value, 'hostname', _('上报主机名 (Hostname)'));
		o.description = _('可选，仅传给 --hostname 参数。');
		o.rmempty = true;

		o = s.option(form.Flag, 'no_tun', _('不创建系统 TUN 网卡 (no_tun)'));
		o.description = _('使用内置 smoltcp 用户态协议栈。一般保持关闭以获得更好的系统互通性。');
		o.rmempty = false;
		o.default = '0';

		o = s.option(form.Value, 'config_server', _('Web 配置服务器 URL (可选)'));
		o.description = _('接入 EasyTier Web 控制台托管时使用完整 URL，例如 udp://config-server.easytier.cn:22020/你的Token。会与本地配置同时加载。');
		o.placeholder = 'udp://config-server.easytier.cn:22020/TOKEN';
		o.rmempty = true;

		return m.render();
	}
});
