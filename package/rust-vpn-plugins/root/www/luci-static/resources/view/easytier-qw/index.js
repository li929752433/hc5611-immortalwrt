'use strict';
'require view';
'require form';

return view.extend({
	render: function() {
		var m, s, o;

		m = new form.Map('easytier_qw', _('EasyTier（纯 Rust · 仅 QUIC/WSS）'),
			_('本插件由 Rust 源码裁剪编译（关闭 KCP / WireGuard / FakeTCP / Socks5 / MagicDNS / 压缩 / UPnP / TCP 打洞等模块），并经纯 Rust 管理插件 rust-vpn-mgr 二次过滤：只放行 quic:// 和 wss:// 地址，tcp://、udp://、ws:// 等其它协议一律自动丢弃。'));

		s = m.section(form.NamedSection, 'main', 'easytier', _('网络与节点设置'));
		s.addremove = false;

		o = s.option(form.Flag, 'enabled', _('启用服务'));
		o.rmempty = false;
		o.default = '1';

		o = s.option(form.Value, 'network_name', _('网络名称 (Network Name)'));
		o.placeholder = 'qw-net';
		o.rmempty = true;

		o = s.option(form.Value, 'network_secret', _('网络密码 (Network Secret)'));
		o.password = true;
		o.rmempty = true;

		o = s.option(form.Value, 'ipv4', _('本机虚拟 IPv4'));
		o.description = _('固定虚拟 IP（如 10.144.1.2）。留空且未勾选 DHCP 时由 EasyTier 自动分配。');
		o.placeholder = '10.144.1.2';
		o.rmempty = true;

		o = s.option(form.Flag, 'dhcp', _('DHCP 自动分配虚拟 IP'));
		o.rmempty = false;
		o.default = '0';

		o = s.option(form.DynamicList, 'listeners', _('监听地址 (Listeners)'),
			_('仅允许 quic:// 或 wss:// 开头。默认 quic://0.0.0.0:11012 与 wss://0.0.0.0:11012；若过滤后为空会自动补一个 quic:// 监听以防启用默认 TCP 监听。'));
		o.placeholder = 'quic://0.0.0.0:11012';
		o.rmempty = true;

		o = s.option(form.DynamicList, 'peers', _('对端节点 (Peers)'),
			_('仅填写 quic:// 或 wss:// 开头的服务器/节点地址。普通 ws:// 或 tcp:// 公共节点不会被连接。'));
		o.placeholder = 'quic://服务器IP:11012';

		o = s.option(form.Value, 'hostname', _('上报主机名 (Hostname)'));
		o.rmempty = true;

		return m.render();
	}
});
