'use strict';
'require view';
'require form';
'require uci';
'require fs';

return view.extend({
	load: function() {
		return uci.load('zerotier');
	},

	render: function() {
		var m, s, o;

		m = new form.Map('zerotier', _('ZeroTier（纯 Rust 管理插件）'),
			_('ZeroTier 核心服务由官方 zerotier 提供；状态查询与组网控制后端由纯 Rust 插件 rust-vpn-mgr 实现。'));

		var statusDiv = E('div', { 'class': 'cbi-section', style: 'padding:10px;margin-bottom:12px;border:1px solid #ccc;border-radius:4px;' }, [
			E('h3', { style: 'margin-top:0;' }, _('节点与网络实时状态')),
			E('pre', { id: 'zt-status-box', style: 'white-space:pre-wrap;word-break:break-all;background:#f7f7f7;padding:8px;' }, _('点击“刷新状态”获取（需已启用并启动 ZeroTier 服务）')),
			E('button', {
				type: 'button',
				'class': 'cbi-button cbi-button-action',
				click: function(ev) {
					ev.preventDefault();
					refreshStatus();
				}
			}, _('刷新状态'))
		]);

		function renderStatus(data) {
			var lines = [];
			var info = data.info || {};
			if (info.address) lines.push('本机 Node ID: ' + info.address);
			if (info.online !== undefined) lines.push('在线状态: ' + (info.online ? '在线 (ONLINE)' : '离线 (OFFLINE)'));
			if (info.version) lines.push('ZeroTier 版本: ' + info.version);
			if (!info.address) lines.push('原始状态: ' + JSON.stringify(info));

			var nets = Array.isArray(data.networks) ? data.networks : [];
			lines.push('', '已加入网络 (' + nets.length + '):');
			nets.forEach(function(n) {
				var ips = (n.assignedAddresses || []).join(', ') || (n.assignedAddressList || []).join(', ') || '未分配IP';
				lines.push('  [' + (n.status || '?') + '] ' + (n.nwid || n.id || '') + ' ' + (n.name || '') + ' IP=' + ips);
			});
			return lines.join('\n');
		}

		function refreshStatus() {
			return fs.exec('/usr/sbin/rust-vpn-mgr', ['zt', 'status']).then(function(res) {
				var box = document.getElementById('zt-status-box');
				if (!box) return;
				try {
					box.textContent = renderStatus(JSON.parse(res.stdout));
				} catch (e) {
					box.textContent = res.stdout || res.stderr || String(e);
				}
			}).catch(function(err) {
				var box = document.getElementById('zt-status-box');
				if (box) box.textContent = '状态查询失败: ' + String(err);
			});
		}

		var mapNode = m.render();

		s = m.section(form.NamedSection, 'global', 'zerotier', _('全局服务设置'));
		s.addremove = false;

		o = s.option(form.Flag, 'enabled', _('启用 ZeroTier 服务'));
		o.rmempty = false;
		o.default = '0';

		o = s.option(form.Value, 'port', _('监听端口 (UDP/TCP)'));
		o.default = '9993';
		o.placeholder = '9993';

		o = s.option(form.Value, 'config_path', _('持久化配置目录（可选）'));
		o.description = _('默认留空（身份密钥会自动保存在 UCI secret 字段中）。也可填 /etc/zerotier 持久保存 moon/planet 配置。');
		o.placeholder = '/etc/zerotier';
		o.rmempty = true;

		s = m.section(form.TypedSection, 'network', _('要加入的 ZeroTier 网络'), _('填入 16 位 Network ID 并勾选启用，保存并应用后自动加入。'));
		s.addremove = true;
		s.anonymous = true;

		o = s.option(form.Flag, 'enabled', _('启用此网络'));
		o.rmempty = false;
		o.default = '1';

		o = s.option(form.Value, 'id', _('Network ID（16位十六进制）'));
		o.rmempty = true;
		o.validate = function(section_id, value) {
			if (!/^[0-9a-fA-F]{16}$/.test(value || '')) {
				return _('Network ID 必须是 16 位十六进制字符');
			}
			return value.toLowerCase();
		};

		o = s.option(form.Flag, 'allow_managed', _('接受托管 IP/路由 (allow_managed)'));
		o.rmempty = false;
		o.default = '1';

		o = s.option(form.Flag, 'allow_global', _('允许公网 IP 路由 (allow_global)'));
		o.rmempty = false;
		o.default = '0';

		o = s.option(form.Flag, 'allow_default', _('允许默认路由走 ZeroTier (allow_default)'));
		o.rmempty = false;
		o.default = '0';

		refreshStatus();

		return E('div', {}, [statusDiv, mapNode]);
	}
});
