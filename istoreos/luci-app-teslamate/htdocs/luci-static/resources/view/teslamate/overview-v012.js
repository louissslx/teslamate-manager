'use strict';
'require view';
'require rpc';
'require ui';

var callStatus = rpc.declare({ object: 'luci.teslamate', method: 'status', expect: {} });
var callDepsCheck = rpc.declare({ object: 'luci.teslamate', method: 'deps_check', expect: {} });
var callTokenStatus = rpc.declare({ object: 'luci.teslamate', method: 'token_status', expect: {} });
var callZhStatus = rpc.declare({ object: 'luci.teslamate', method: 'zh_status', expect: {} });
var callApplyZh = rpc.declare({ object: 'luci.teslamate', method: 'apply_zh', expect: {} });
var callCheckUpdate = rpc.declare({ object: 'luci.teslamate', method: 'check_update', expect: {} });
var callSelfUpdateCheck = rpc.declare({ object: 'luci.teslamate', method: 'self_update_check', expect: {} });
var callRunSelfUpdate = rpc.declare({ object: 'luci.teslamate', method: 'run_self_update', params: ['confirm_self_update'], expect: {} });
var callRunBackup = rpc.declare({ object: 'luci.teslamate', method: 'run_backup', expect: {} });
var callFakeipCheck = rpc.declare({ object: 'luci.teslamate', method: 'fakeip_check', expect: {} });
var callGetLogs = rpc.declare({ object: 'luci.teslamate', method: 'get_logs', params: ['service', 'lines'], expect: {} });
var callBackupList = rpc.declare({ object: 'luci.teslamate', method: 'backup_list', expect: {} });
var callBackupScheduleGet = rpc.declare({ object: 'luci.teslamate', method: 'backup_schedule_get', expect: {} });
var callBackupScheduleSet = rpc.declare({
	object: 'luci.teslamate',
	method: 'backup_schedule_set',
	params: ['enabled', 'hour', 'minute', 'weekday', 'keep_count'],
	expect: {}
});
var callBackupDelete = rpc.declare({
	object: 'luci.teslamate',
	method: 'backup_delete',
	params: ['file', 'confirm_name', 'confirm_token'],
	expect: {}
});
var callBackupPin = rpc.declare({
	object: 'luci.teslamate',
	method: 'backup_pin',
	params: ['file', 'pinned'],
	expect: {}
});
var callBackupPruneDryrun = rpc.declare({
	object: 'luci.teslamate',
	method: 'backup_prune_dryrun',
	expect: {}
});
var callGrafanaChangePassword = rpc.declare({
	object: 'luci.teslamate',
	method: 'grafana_change_password',
	params: ['mode', 'username', 'old_password', 'new_password', 'confirm_password'],
	expect: {}
});
var callCnDashStatus = rpc.declare({ object: 'luci.teslamate', method: 'cn_dashboards_status', expect: {} });
var callCnDashCheck = rpc.declare({ object: 'luci.teslamate', method: 'cn_dashboards_check', params: ['repo'], expect: {} });
var callCnDashImport = rpc.declare({ object: 'luci.teslamate', method: 'cn_dashboards_import', params: ['repo', 'source_dir', 'auto_zh', 'overwrite_conflicts'], expect: {} });
var callCnDashPreview = rpc.declare({ object: 'luci.teslamate', method: 'cn_dashboards_preview', params: ['repo', 'source_dir'], expect: {} });
var callCnDashUninstall = rpc.declare({ object: 'luci.teslamate', method: 'cn_dashboards_uninstall', params: ['repo'], expect: {} });
// 页面构建号与 common/lib.sh TM_PAGE_BUILD 同步递增；后端 status 返回不一致说明页面是旧缓存版
// 只许 [A-Za-z0-9_-]：LuCI require 把类名里的 . 换成 /，带点构建号会拼错 URL 导致白屏
var TM_PAGE_BUILD_JS = '0-1-2-20261225-gemini3';
var callCnDashVerify = rpc.declare({ object: 'luci.teslamate', method: 'cn_dashboards_verify', params: ['repo'], expect: {} });
var callRunUpgrade = rpc.declare({
	object: 'luci.teslamate',
	method: 'run_upgrade',
	params: ['target_version', 'compose_dir', 'confirm_upgrade'],
	expect: {}
});
var callRollbackDryrun = rpc.declare({ object: 'luci.teslamate', method: 'rollback_dryrun', expect: {} });
var callRunRollback = rpc.declare({
	object: 'luci.teslamate',
	method: 'run_rollback',
	params: ['confirm_rollback', 'confirm_backup'],
	expect: {}
});
var callTaskStatus = rpc.declare({ object: 'luci.teslamate', method: 'task_status', params: ['task_id'], expect: {} });
var callTaskList = rpc.declare({ object: 'luci.teslamate', method: 'task_list', expect: {} });
var callBundleList = rpc.declare({ object: 'luci.teslamate', method: 'bundle_list', expect: {} });
var callBundleExport = rpc.declare({
	object: 'luci.teslamate',
	method: 'bundle_export',
	params: ['passphrase', 'confirm_passphrase', 'require_grafana_db'],
	expect: {}
});
var callBundleInspect = rpc.declare({
	object: 'luci.teslamate',
	method: 'bundle_inspect',
	params: ['file', 'passphrase'],
	expect: {}
});
var callBundleImport = rpc.declare({
	object: 'luci.teslamate',
	method: 'bundle_import',
	params: ['file', 'passphrase', 'confirm_import', 'confirm_bundle'],
	expect: {}
});
var callPortGet = rpc.declare({ object: 'luci.teslamate', method: 'port_get', expect: {} });
var callPortCheck = rpc.declare({
	object: 'luci.teslamate',
	method: 'port_check',
	params: ['teslamate_port', 'grafana_port'],
	expect: {}
});
var callPortChange = rpc.declare({
	object: 'luci.teslamate',
	method: 'port_change',
	params: ['teslamate_port', 'grafana_port', 'compose_dir', 'confirm_port'],
	expect: {}
});
var callDiagPreview = rpc.declare({ object: 'luci.teslamate', method: 'diag_preview', expect: {} });
var callDiagGenerate = rpc.declare({ object: 'luci.teslamate', method: 'diag_generate', expect: {} });
var callDiagSummary = rpc.declare({ object: 'luci.teslamate', method: 'diag_summary', expect: {} });
var callDockerDisk = rpc.declare({ object: 'luci.teslamate', method: 'docker_disk', expect: {} });
var callDockerPruneImages = rpc.declare({
	object: 'luci.teslamate',
	method: 'docker_prune_images',
	params: ['confirm_prune'],
	expect: {}
});
var callAlertStatus = rpc.declare({ object: 'luci.teslamate', method: 'alert_status', expect: {} });
var callAlertConfigGet = rpc.declare({ object: 'luci.teslamate', method: 'alert_config_get', expect: {} });
var callAlertConfigSet = rpc.declare({
	object: 'luci.teslamate',
	method: 'alert_config_set',
	params: ['enabled', 'type', 'webhook_url', 'clear_url', 'secret', 'clear_secret', 'telegram_chat_id', 'cooldown_hours', 'disk_warn_mb'],
	expect: {}
});
var callAlertTest = rpc.declare({ object: 'luci.teslamate', method: 'alert_test', expect: {} });
var callWizardStatus = rpc.declare({ object: 'luci.teslamate', method: 'wizard_status', expect: {} });
var callWizardStep = rpc.declare({
	object: 'luci.teslamate',
	method: 'wizard_step',
	params: ['step', 'lan_ip', 'teslamate_port', 'grafana_port', 'tz', 'cn_dashboards_tarball', 'overwrite', 'confirm_overwrite', 'confirm_ack'],
	expect: {}
});
var callWizardRollback = rpc.declare({
	object: 'luci.teslamate',
	method: 'wizard_rollback',
	params: ['confirm_rollback', 'confirm_ack', 'delete_env', 'confirm_delete_env'],
	expect: {}
});
var callOffsiteStatus = rpc.declare({ object: 'luci.teslamate', method: 'offsite_status', expect: {} });
var callOffsiteConfigGet = rpc.declare({ object: 'luci.teslamate', method: 'offsite_config_get', expect: {} });
var callOffsiteUpload = rpc.declare({
	object: 'luci.teslamate',
	method: 'offsite_upload',
	params: ['remote', 'file', 'dry_run'],
	expect: {}
});

var DEFAULT_NIKKI_WHITELIST = [
	'# Nikki / Mihomo / OpenClash (dns.fake-ip-filter)',
	'- "+.tesla.cn"',
	'- "+.tesla.com"',
	'- "+.teslamotors.com"',
	'- "auth.tesla.cn"',
	'- "auth.tesla.com"',
	'- "owner-api.teslamotors.com"'
].join('\n');

var I18N_STORAGE_KEY = 'teslamate_ui_lang';
var I18N_DICT = { zh: { ui: {} }, en: { ui: {} } };
var I18N_LANG = 'zh';
var I18N_PREF = 'auto';

function normalizeLang(raw) {
	var s = String(raw || '').toLowerCase().replace(/_/g, '-');
	if (s.indexOf('en') === 0) return 'en';
	if (s.indexOf('zh') === 0) return 'zh';
	return '';
}

function resolveLang() {
	var pref = 'auto';
	try {
		var saved = window.localStorage ? window.localStorage.getItem(I18N_STORAGE_KEY) : '';
		if (saved === 'zh' || saved === 'en' || saved === 'auto') pref = saved;
	} catch (e) {}
	I18N_PREF = pref;
	if (pref === 'zh' || pref === 'en') {
		I18N_LANG = pref;
		return I18N_LANG;
	}
	var luciLang = (typeof L !== 'undefined' && L.env && L.env.lang) ? normalizeLang(L.env.lang) : '';
	if (luciLang) {
		I18N_LANG = luciLang;
		return I18N_LANG;
	}
	var navRaw = (typeof navigator !== 'undefined') ? (navigator.language || (navigator.languages && navigator.languages[0]) || '') : '';
	var navLang = normalizeLang(navRaw);
	I18N_LANG = navLang || 'zh';
	return I18N_LANG;
}

function localeUrl(lang) {
	if (typeof L !== 'undefined' && typeof L.resource === 'function') {
		return L.resource('view/teslamate/locales/' + lang + '.json');
	}
	return '/luci-static/resources/view/teslamate/locales/' + lang + '.json';
}

function loadLocaleJson(lang) {
	return fetch(localeUrl(lang), { cache: 'no-cache' }).then(function(resp) {
		if (!resp || !resp.ok) return { ui: {} };
		return resp.json();
	}).then(function(doc) {
		return (doc && typeof doc === 'object' && doc.ui && typeof doc.ui === 'object') ? doc : { ui: {} };
	}).catch(function() {
		return { ui: {} };
	});
}

function loadLocales() {
	resolveLang();
	return Promise.all([loadLocaleJson('zh'), loadLocaleJson('en')]).then(function(arr) {
		I18N_DICT.zh = arr[0] || { ui: {} };
		I18N_DICT.en = arr[1] || { ui: {} };
		return I18N_DICT;
	});
}

function t(key, vars) {
	var curUi = (I18N_DICT[I18N_LANG] && I18N_DICT[I18N_LANG].ui) || {};
	var zhUi = (I18N_DICT.zh && I18N_DICT.zh.ui) || {};
	var val = curUi[key];
	if (typeof val !== 'string' || !val.trim()) {
		val = zhUi[key];
	}
	if (typeof val !== 'string' || !val.trim()) {
		if (typeof console !== 'undefined' && console.warn) {
			console.warn('[teslamate-i18n] missing locale key:', key);
		}
		var fallback = (I18N_LANG === 'en') ? (curUi['ui.common.missing_text'] || 'Unavailable text') : (zhUi['ui.common.missing_text'] || '文案暂缺');
		return fallback;
	}
	if (vars && typeof vars === 'object') {
		Object.keys(vars).forEach(function(k) {
			val = val.split('{' + k + '}').join(String(vars[k]));
		});
	}
	return val;
}

function copyTextSafe(text, statusEl, sourceEl) {
	var content = String(text || '');
	function showTip(ok, msg) {
		if (!statusEl) return;
		statusEl.textContent = msg;
		statusEl.style.color = ok ? '#2e7d32' : '#c62828';
		statusEl.style.fontWeight = '600';
	}
	function openManualCopyFallback() {
		showTip(false, t('ui.common.copy_manual_tip'));
		if (sourceEl && typeof sourceEl.focus === 'function' && typeof sourceEl.select === 'function') {
			try {
				sourceEl.focus();
				sourceEl.select();
				if (typeof sourceEl.setSelectionRange === 'function') {
					sourceEl.setSelectionRange(0, content.length);
				}
			} catch (e) {}
		}
		var manualTa = E('textarea', {
			readonly: 'readonly',
			rows: '10',
			style: 'width:100%;font-family:monospace;font-size:12px;background:#f8f9fa;border:1px solid #ccc;padding:8px;box-sizing:border-box;margin-top:8px;'
		}, content);
		ui.showModal(t('ui.common.copy_manual_title'), [
			E('p', { style: 'font-size:13px;color:#333;' }, t('ui.common.copy_manual_desc')),
			manualTa,
			E('div', { 'class': 'right', style: 'margin-top:12px;' }, [
				E('button', { 'class': 'btn cbi-button', click: ui.hideModal }, t('ui.common.close'))
			])
		]);
		window.setTimeout(function() {
			try {
				manualTa.focus();
				manualTa.select();
				manualTa.setSelectionRange(0, content.length);
			} catch (e) {}
		}, 60);
	}
	function fallbackCopy() {
		try {
			var ta = document.createElement('textarea');
			ta.value = content;
			ta.setAttribute('readonly', '');
			ta.style.position = 'fixed';
			ta.style.top = '0';
			ta.style.left = '0';
			ta.style.width = '2em';
			ta.style.height = '2em';
			ta.style.padding = '0';
			ta.style.border = 'none';
			ta.style.outline = 'none';
			ta.style.boxShadow = 'none';
			ta.style.background = 'transparent';
			ta.style.opacity = '0';
			ta.style.fontSize = '16px';
			document.body.appendChild(ta);
			ta.focus({ preventScroll: true });
			ta.select();
			if (typeof ta.setSelectionRange === 'function') {
				ta.setSelectionRange(0, content.length);
			}
			var ok = document.execCommand('copy');
			document.body.removeChild(ta);
			if (ok) {
				showTip(true, t('ui.common.copy_ok'));
			} else {
				openManualCopyFallback();
			}
		} catch (e) {
			openManualCopyFallback();
		}
	}
	if (!content.trim()) {
		showTip(false, t('ui.common.copy_empty'));
		return;
	}
	if (navigator.clipboard && typeof navigator.clipboard.writeText === 'function' && window.isSecureContext) {
		navigator.clipboard.writeText(content).then(function() {
			showTip(true, t('ui.common.copy_ok'));
		}).catch(function() {
			fallbackCopy();
		});
	} else {
		fallbackCopy();
	}
}

function textOrUnknown(val) {
	if (val === undefined || val === null || val === '')
		return t('ui.common.unknown');
	return String(val);
}

// 后端脚本消息为中文原文，前端按当前语言映射已知文案（未知文案原样显示，不吞信息）
function localizeBackendText(val) {
	if (val === undefined || val === null || val === '') return textOrUnknown(val);
	var s = String(val).trim(), m;
	if (s === '正常') return t('backend.health.ok');
	if (s === '异常或未响应') return t('backend.health.bad');
	if (s === '未知') return t('backend.health.unknown');
	if (s === '有效（正常）') return t('token.status.valid');
	if (s === '长期未刷新（建议关注）') return t('token.status.expiring');
	if (s === '可能已失效（需重新登录）') return t('token.status.invalid');
	if (s === '未登录 / 无令牌') return t('token.status.missing');
	if (s.indexOf('已检测到有效令牌记录') === 0) return t('backend.token.valid_summary');
	if (s.indexOf('当前数据库中尚无特斯拉令牌') === 0) return t('backend.token.missing_summary');
	if (s.indexOf('TeslaMate 近期日志出现令牌刷新失败') === 0) return t('backend.token.invalid_summary');
	if ((m = s.match(/^检测到已有令牌，但距离上次刷新已过去 (\d+) 天/))) return t('backend.token.expiring_summary', { days: m[1] });
	if (s.indexOf('数据库容器未运行') === 0) return t('backend.token.unknown_summary');
	if (s.indexOf('未检测到 docker 命令') === 0) return t('backend.token.no_docker_summary');
	if (s.indexOf('只读查询 tokens 表失败') === 0) return t('backend.token.query_failed_summary');
	if (s === '环境体检通过') return t('backend.wizard.preflight_ok');
	if (s.indexOf('检测到已有 TeslaMate 容器') === 0) return t('backend.wizard.existing');
	if (s.indexOf('未检测到已有容器或数据卷') === 0) return t('backend.wizard.fresh');
	if (s.indexOf('只读接管模式已硬锁定') === 0) return t('backend.wizard.readonly_locked');
	if ((m = s.match(/^工具已是最新版（(.+)）。$/))) return t('backend.selfupdate.latest', { version: m[1] });
	if ((m = s.match(/^发现工具新版 ([^）\s]+)（当前 ([^）\s]+)）/))) return t('backend.selfupdate.available', { latest: m[1], current: m[2] });
	if ((m = s.match(/^当前已是官方最新版本 \((.+)\)。$/))) return t('backend.update.latest', { version: m[1] });
	if ((m = s.match(/^发现官方新版本 ([^）\s]+)（当前 ([^）\s]+)）/))) return t('backend.update.available', { latest: m[1], current: m[2] });
	if ((m = s.match(/^当前版本 (\S+) 比官方最新正式版 (\S+) 还新/))) return t('backend.update.newer', { current: m[1], latest: m[2] });
	if ((m = s.match(/^磁盘可用空间充足（(\d+) MB >= (\d+) MB）$/))) return t('backend.disk.ok', { free: m[1], min: m[2] });
	if ((m = s.match(/^磁盘可用空间偏低（仅剩 (\d+) MB.*至少预留 (\d+) MB）$/))) return t('backend.disk.low', { free: m[1], min: m[2] });
	return s;
}

var TM_TS_STALE_MS = 5 * 60 * 1000;
function tmTimestampStale(ts) {
	var parsed = Date.parse(String(ts || '').replace(' ', 'T'));
	return !isNaN(parsed) && (Date.now() - parsed) > TM_TS_STALE_MS;
}
function makeTimestampBadge(ts) {
	var stale = tmTimestampStale(ts);
	return E('span', {
		'class': 'tm-ts-badge' + (stale ? ' is-stale' : ''),
		'data-ts': String(ts || ''),
		title: stale ? t('ui.common.stale_hint') : ''
	}, t('ui.common.checked_at', { time: textOrUnknown(ts) }) + (stale ? (' ' + t('ui.common.stale')) : ''));
}
// 采集时间会随停留变旧：每 30 秒复检所有时间徽章，超 5 分钟标「旧数据」，免得把旧数当新数
var tmTsTimerStarted = false;
function startTimestampStaleTimer() {
	if (tmTsTimerStarted) return;
	tmTsTimerStarted = true;
	window.setInterval(function() {
		var badges = document.querySelectorAll('.tm-ts-badge[data-ts]');
		for (var i = 0; i < badges.length; i++) {
			var ts = badges[i].getAttribute('data-ts');
			if (ts && tmTimestampStale(ts) && !badges[i].classList.contains('is-stale')) {
				badges[i].classList.add('is-stale');
				badges[i].title = t('ui.common.stale_hint');
				badges[i].textContent += ' ' + t('ui.common.stale');
			}
		}
	}, 30000);
}

function formatBytes(bytes) {
	if (bytes === undefined || bytes === null || isNaN(Number(bytes)))
		return t('ui.common.unknown');
	var n = Number(bytes);
	if (n < 1024) return n + ' B';
	if (n < 1024 * 1024) return (n / 1024).toFixed(1) + ' KB';
	return (n / (1024 * 1024)).toFixed(2) + ' MB';
}

function makeInlineStyles() {
	return E('style', {}, [
		'.tm-panel { max-width: 1120px; }',
		'.tm-ts-badge { font-size: 12px; color: #666; margin-left: 8px; font-weight: normal; white-space: nowrap; }',
		'.tm-ts-badge.is-stale { color: #b26a00; font-weight: 700; background: #fff3cd; border: 1px solid #ffe08a; border-radius: 3px; padding: 1px 6px; }',
		'.tm-pack-row { display: flex; justify-content: space-between; align-items: center; gap: 8px; flex-wrap: wrap; margin: 4px 0; padding: 6px 8px; box-sizing: border-box; width: 100%; max-width: 100%; }',
		'.tm-pack-row-text { font-size: 13px; flex: 1 1 220px; min-width: 0; overflow-wrap: anywhere; word-break: break-word; padding-left: 2px; box-sizing: border-box; }',
		'.tm-tabs-wrap { position: relative; margin: 12px 0 14px 0; }',
		'.tm-tabs-wrap::after { content: ""; position: absolute; top: 0; right: 0; bottom: 2px; width: 38px; pointer-events: none; background: linear-gradient(to right, rgba(255,255,255,0), rgba(255,255,255,0.96) 78%); transition: opacity 0.2s ease; opacity: 1; }',
		'.tm-tabs-wrap.is-scrolled-end::after { opacity: 0; }',
		'.tm-tabs { display: flex; gap: 6px; flex-wrap: nowrap; overflow-x: auto; border-bottom: 2px solid #d9d9d9; padding-bottom: 6px; padding-right: 28px; -webkit-overflow-scrolling: touch; scrollbar-width: thin; }',
		'.tm-tab-btn { flex: 0 0 auto; min-height: 38px; padding: 6px 14px; border: 1px solid #ccc; border-radius: 4px 4px 0 0; background: #f5f5f5; color: #333; cursor: pointer; font-size: 14px; font-weight: 500; white-space: nowrap; }',
		'.tm-tab-btn.active { background: #0069d6; color: #fff; border-color: #0069d6; }',
		'.tm-tab-stage { min-height: 460px; }',
		'.tm-tab-pane { display: none; }',
		'.tm-tab-pane.active { display: block; }',
		'.tm-table-wrap { width: 100%; overflow-x: auto; -webkit-overflow-scrolling: touch; margin-top: 8px; }',
		'.tm-form-grid { display: grid; grid-template-columns: repeat(auto-fit, minmax(220px, 1fr)); gap: 10px 14px; margin: 10px 0; }',
		'.tm-field { display: flex; flex-direction: column; gap: 4px; }',
		'.tm-field label { font-size: 13px; font-weight: 600; color: #333; }',
		'.tm-field input, .tm-field select { min-height: 36px; padding: 4px 8px; box-sizing: border-box; width: 100%; }',
		'.tm-actions { display: flex; gap: 8px; flex-wrap: wrap; align-items: center; margin: 8px 0; }',
		'.tm-actions .btn { min-height: 36px; }',
		'.tm-danger-row { width: 100%; flex-basis: 100%; display: flex; flex-wrap: wrap; gap: 10px; align-items: center; margin-top: 14px; padding-top: 10px; border-top: 1px dashed #ef9a9a; }',
		'.tm-row-actions { display: flex; flex-wrap: wrap; gap: 8px; align-items: center; }',
		'.tm-row-danger { margin-left: 8px; }',
		'.tm-result-slot { margin-top: 10px; min-height: 36px; }',
		'.tm-badge-old { display: inline-block; padding: 2px 6px; border-radius: 3px; font-size: 11px; background: #fff3cd; color: #856404; border: 1px solid #ffeeba; margin-left: 6px; }',
		'.tm-badge-ok { display: inline-block; padding: 2px 6px; border-radius: 3px; font-size: 12px; background: #e8f5e9; color: #2e7d32; font-weight: 600; }',
		'.tm-badge-warn { display: inline-block; padding: 2px 6px; border-radius: 3px; font-size: 12px; background: #fff3e0; color: #e65100; font-weight: 600; }',
		'.tm-badge-err { display: inline-block; padding: 2px 6px; border-radius: 3px; font-size: 12px; background: #ffebee; color: #c62828; font-weight: 600; }',
		'.tm-log-pre { max-height: 340px; overflow: auto; background: #1e1e1e; color: #dcdcdc; padding: 10px; border-radius: 4px; font-size: 12px; margin-top: 8px; white-space: pre-wrap; word-break: break-all; }',
		'.tm-guide-card { border: 1px solid #e0e0e0; border-radius: 6px; padding: 12px 14px; margin-bottom: 12px; background: #fafafa; }',
		'.tm-active-tasks-bar { margin-bottom: 10px; }',
		'.tm-alert-pill { display: inline-flex; align-items: center; gap: 6px; padding: 6px 12px; min-height: 36px; border-radius: 999px; border: 1px solid #c8e6c9; background: #e8f5e9; color: #2e7d32; font-size: 13px; font-weight: 600; cursor: pointer; }',
		'.tm-alert-pill.is-active { border-color: #ef9a9a; background: #ffebee; color: #c62828; }',
		'.tm-alert-dot-ind { width: 9px; height: 9px; border-radius: 50%; background: #2e7d32; display: inline-block; flex-shrink: 0; }',
		'.tm-alert-pill.is-active .tm-alert-dot-ind { background: #c62828; box-shadow: 0 0 0 3px rgba(198,40,40,0.22); }',
		'.tm-alert-center { border: 1px solid #e0e0e0; border-radius: 6px; padding: 10px 14px; margin-bottom: 10px; background: #fff; }',
		'.tm-alert-center.is-active { border-color: #ef9a9a; background: #fff8f8; }',
		'.tm-alert-list { list-style: none; margin: 8px 0 0 0; padding: 0; display: flex; flex-direction: column; gap: 8px; }',
		'.tm-alert-item { display: flex; justify-content: space-between; align-items: center; flex-wrap: wrap; gap: 8px; padding: 8px 10px; border: 1px solid #eee; border-radius: 4px; background: #fff; }',
		'.tm-wizard-card { border: 1px solid #bbdefb; border-radius: 8px; padding: 14px 16px; margin-bottom: 12px; background: #f8fbff; }',
		'.tm-wizard-steps { display: grid; grid-template-columns: repeat(auto-fit, minmax(150px, 1fr)); gap: 8px; margin: 10px 0; }',
		'.tm-wizard-step { border: 1px solid #dce6f2; border-radius: 6px; padding: 8px 10px; background: #fff; font-size: 12px; }',
		'.tm-wizard-step.is-done { border-color: #a5d6a7; background: #f1f8e9; }',
		'.tm-wizard-step.is-failed { border-color: #ef9a9a; background: #ffebee; }',
		'.tm-wizard-step.is-blocked { border-color: #ffe082; background: #fffde7; opacity: 0.85; }',
		'.tm-panel input, .tm-panel select, .tm-panel textarea { scroll-margin-bottom: 140px; }',
		'@media (max-width: 768px) {',
		'  .tm-form-grid { grid-template-columns: 1fr; }',
		'  .tm-field input, .tm-field select { min-height: 44px; font-size: 16px; }',
		'  .tm-actions { flex-direction: column; align-items: stretch; gap: 10px; }',
		'  .tm-actions .btn, .tm-actions a.btn, .tm-panel .btn, .tm-panel button.cbi-button, .tm-panel a.btn { min-height: 44px; padding: 10px 14px; display: inline-flex; align-items: center; justify-content: center; text-align: center; box-sizing: border-box; }',
		'  .tm-actions .btn, .tm-actions a.btn { width: 100%; }',
		'  .tm-danger-row { margin-top: 18px; padding-top: 14px; flex-direction: column; align-items: stretch; }',
		'  .tm-danger-row .btn { width: 100%; min-height: 44px; }',
		'  .tm-row-actions { flex-direction: column; align-items: stretch; gap: 10px; }',
		'  .tm-row-actions .btn { width: 100%; min-height: 44px; margin-right: 0 !important; }',
		'  .tm-row-danger { margin-left: 0; margin-top: 6px; }',
		'  .tm-tab-btn { min-height: 44px; font-size: 13px; padding: 8px 12px; }',
		'  .tm-pack-row { flex-direction: column; align-items: stretch; }',
		'  .tm-pack-row .btn { width: 100%; min-height: 44px; }',
		'  .tm-ts-badge { white-space: normal; }',
		'}'
	].join('\n'));
}

// 统一异步任务轮询器：避免长操作触发 LuCI/ubus 超时
function startTaskPolling(taskId, boxEl, onComplete) {
	boxEl.innerHTML = '';
	var statusLine = E('p', { style: 'font-weight:bold;' }, t('ui.task.started', { id: taskId }));
	var progressLine = E('p', { style: 'font-size:13px;margin:4px 0;' }, '');
	var pullLine = E('p', { style: 'font-size:12px;color:#555;margin:4px 0;' }, '');
	var slowLine = E('p', { style: 'font-size:12px;color:#b26a00;margin:4px 0;display:none;' }, t('ui.task.slow_hint'));
	var logBox = E('pre', { 'class': 'tm-log-pre', style: 'max-height:200px;' }, t('ui.task.waiting_output'));
	boxEl.appendChild(E('div', { 'class': 'alert-message notice' }, [statusLine, progressLine, pullLine, slowLine, logBox]));

	var attempts = 0;
	var maxAttempts = 900; // 最长轮询约 30 分钟（拉镜像经代理可能很慢）
	var startedMs = Date.now();
	var lastStepText = '';
	// 单次轮询失败先重试：自更新装包会重启 rpcd，期间几次请求失败是正常的，别一次就判死
	var consecutiveFailures = 0;
	var maxConsecutiveFailures = 8; // 约 8 次 x 3 秒，够 rpcd 重启恢复

	function fmtElapsed(ms) {
		var s = Math.max(0, Math.floor(ms / 1000)); // 服务器时钟快于本机时防负数
		var m = Math.floor(s / 60);
		s = s % 60;
		return m > 0 ? (m + t('ui.task.min') + s + t('ui.task.sec')) : (s + t('ui.task.sec'));
	}
	function renderElapsed() {
		var elapsedText = t('ui.task.elapsed', { time: fmtElapsed(Date.now() - startedMs) });
		progressLine.textContent = lastStepText ? (lastStepText + ' · ' + elapsedText) : elapsedText;
	}
	var elapsedTimer = window.setInterval(renderElapsed, 1000);
	renderElapsed();

	function renderProgress(res) {
		var log = res.log_tail || '';
		var lines = log.split('\n');
		// 最近一步：[STEP]/[ROLLBACK] 后可带或不带 HH:MM:SS 时间戳
		for (var i = lines.length - 1; i >= 0; i--) {
			var m = lines[i].match(/\[(?:STEP|ROLLBACK)\]\s*(?:\d{1,2}:\d{2}:\d{2}\s*)?(.*)/);
			if (m && m[1] && m[1].trim()) { lastStepText = m[1].trim(); break; }
		}
		renderElapsed();
		// 拉镜像层进度简要统计
		var pulling = 0, downloading = 0, extracting = 0, doneLayers = 0;
		lines.forEach(function(l) {
			if (/Pulling fs layer|Waiting/.test(l)) pulling++;
			else if (/Downloading/.test(l)) downloading++;
			else if (/Extracting/.test(l)) extracting++;
			else if (/Pull complete|Already exists/.test(l)) doneLayers++;
		});
		if (pulling + downloading + extracting + doneLayers > 0) {
			pullLine.textContent = t('ui.task.pull_progress', { done: doneLayers, downloading: downloading, extracting: extracting, waiting: pulling });
		}
		// 最近日志（尾部 14 行）
		var tail = lines.filter(function(l) { return l.trim(); }).slice(-14);
		if (tail.length) {
			logBox.textContent = tail.join('\n');
			logBox.scrollTop = logBox.scrollHeight;
		}
		// 单步超 3 分钟无新日志：提示网络慢可继续等。
		// log_updated_at=0/缺失（还没产生日志文件）时按任务已运行时间判断，同样能触发。
		var noLogSec;
		if (res.log_updated_at && res.server_now) {
			noLogSec = res.server_now - res.log_updated_at;
		} else {
			noLogSec = Math.floor((Date.now() - startedMs) / 1000);
		}
		slowLine.style.display = (noLogSec > 180) ? '' : 'none';
	}

	function retryOrFail(errText, finalRes) {
		consecutiveFailures++;
		if (consecutiveFailures <= maxConsecutiveFailures) {
			statusLine.textContent = (I18N_LANG === 'en')
				? ('Temporarily cannot reach the backend (it may be restarting), retrying (' + consecutiveFailures + '/' + maxConsecutiveFailures + ')...')
				: ('暂时联系不上后台（可能正在重启服务），正在重试（' + consecutiveFailures + '/' + maxConsecutiveFailures + '）...');
			window.setTimeout(tick, 3000);
			return;
		}
		window.clearInterval(elapsedTimer);
		statusLine.textContent = errText;
		if (onComplete) onComplete(false, finalRes);
	}

	function tick() {
		callTaskStatus(taskId).then(function(res) {
			res = res || {};
			if (!res.ok || !res.task) {
				// 任务记录真不存在/非法 ID 不重试，其余（rpcd 重启等）先重试几次
				var errStr = String(res.error || '');
				if (/未找到|非法/.test(errStr)) {
					window.clearInterval(elapsedTimer);
					statusLine.textContent = t('ui.task.query_failed', { err: textOrUnknown(res.error) });
					if (onComplete) onComplete(false, res);
					return;
				}
				retryOrFail(t('ui.task.query_failed', { err: textOrUnknown(res.error) }), res);
				return;
			}
			consecutiveFailures = 0;
			attempts++;
			var task = res.task;
			if (task.started_at) {
				var parsed = Date.parse(String(task.started_at).replace(' ', 'T'));
				if (!isNaN(parsed) && parsed <= Date.now()) startedMs = parsed;
			}
			renderProgress(res);
			if (task.state === 'running') {
				statusLine.textContent = t('ui.task.running');
				if (attempts < maxAttempts) {
					window.setTimeout(tick, 2000);
				} else {
					window.clearInterval(elapsedTimer);
					statusLine.textContent = t('ui.task.timeout');
					if (onComplete) onComplete(false, res);
				}
				return;
			}
			window.clearInterval(elapsedTimer);
			var ok = (task.state === 'success');
			var finalMsg = (res.result && (res.result.message || res.result.error)) || task.message || (ok ? t('ui.task.done') : t('ui.task.failed'));
			boxEl.innerHTML = '';
			boxEl.appendChild(E('div', { 'class': ok ? 'alert-message notice' : 'alert-message warning' }, [
				E('p', { style: 'font-weight:bold;' }, (ok ? t('ui.task.success_prefix') : t('ui.task.failed_prefix')) + finalMsg),
				E('p', { style: 'font-size:12px;color:#555;' }, t('ui.task.time_range', { start: textOrUnknown(task.started_at), end: textOrUnknown(task.finished_at) })),
				res.log_tail ? E('details', { style: 'margin-top:6px;' }, [
					E('summary', { style: 'cursor:pointer;font-size:12px;color:#555;' }, t('ui.task.raw_log')),
					E('pre', { 'class': 'tm-log-pre', style: 'max-height:220px;' }, res.log_tail)
				]) : E('span', {})
			]));
			if (onComplete) onComplete(ok, res);
		}).catch(function(err) {
			retryOrFail(t('ui.task.poll_error', { err: String(err) }), { error: String(err) });
		});
	}

	window.setTimeout(tick, 1200);
}

return view.extend({
	load: function() {
		// 首屏仅拉当前 Tab (Tab 1 总览与状态) 必需接口 + 活跃任务列表 + 双语 JSON，其余 Tab 切换时懒加载
		return Promise.all([
			callStatus().catch(function() { return { ok: false }; }),
			callDepsCheck().catch(function() { return { ok: false, all_ready: true }; }),
			callTokenStatus().catch(function() { return { ok: false, status: 'unknown' }; }),
			callTaskList().catch(function() { return { ok: false, tasks: [] }; }),
			loadLocales()
		]);
	},

	render: function(data) {
		var statusData = data[0] || {};
		var depsData = data[1] || {};
		var tokenData = data[2] || {};
		var taskListData = data[3] || {};
		var zhData = {};
		var backupListData = {};
		var schedData = {};
		var cnDashData = {};
		var bundleListData = {};
		var portData = {};

		var TAB_CACHE_TTL_MS = 30000;
		var tabCache = {
			status: { loadedAt: Date.now(), loading: false },
			backup: { loadedAt: 0, loading: false },
			upgrade: { loadedAt: 0, loading: false },
			settings: { loadedAt: 0, loading: false },
			guide: { loadedAt: 0, loading: false }
		};

		startTimestampStaleTimer();
		var lanHost = statusData.lan_ip || window.location.hostname || '';
		var tmPort = textOrUnknown(statusData.teslamate_port || '4000');
		var gfPort = textOrUnknown(statusData.grafana_port || '3000');
		var tmUrl = lanHost ? ('http://' + lanHost + ':' + tmPort) : '#';
		var gfUrl = lanHost ? ('http://' + lanHost + ':' + gfPort) : '#';
		// 工具版本小标：只显示后端 status 返回的 tool_version，前端不写死；
		// 取不到或格式异常就隐藏，宁可不显示也不显示假版本。
		var toolVersionBadgeEl = E('span', {
			'class': 'tm-tool-version-badge',
			style: 'display:none;font-size:12px;font-weight:700;color:#16324a;background:#dbeafe;border:1px solid #93c5fd;border-radius:999px;padding:2px 10px;white-space:nowrap;line-height:1.6;'
		}, '');
		function updateToolVersionBadge(st) {
			var v = String((st && st.tool_version) || '').trim().replace(/^v/i, '');
			if (/^[0-9]+(\.[0-9]+){1,3}(-[A-Za-z0-9.-]+)?$/.test(v)) {
				toolVersionBadgeEl.textContent = t('ui.header.tool_version', { version: v });
				toolVersionBadgeEl.style.display = 'inline-block';
			} else {
				toolVersionBadgeEl.textContent = '';
				toolVersionBadgeEl.style.display = 'none';
			}
		}
		updateToolVersionBadge(statusData);
		var pageStaleEl = E('div', { 'class': 'alert-message warning', style: 'display:none;margin-bottom:10px;' }, [
			E('span', {}, t('ui.header.page_stale') + ' '),
			E('button', { 'class': 'btn cbi-button cbi-button-apply', click: function() { window.location.reload(); } },
				(I18N_LANG === 'en') ? 'Load new page' : '加载新版页面')
		]);
		function updatePageStale(st) {
			var build = String((st && st.page_build) || '');
			pageStaleEl.style.display = (build && build !== TM_PAGE_BUILD_JS) ? '' : 'none';
		}
		updatePageStale(statusData);

		var tmLinkEl = E('a', { 'class': 'btn cbi-button cbi-button-action', href: tmUrl, target: '_blank', rel: 'noopener noreferrer' }, t('ui.entry.open_teslamate', { port: tmPort }));
		var gfLinkEl = E('a', { 'class': 'btn cbi-button cbi-button-action', href: gfUrl, target: '_blank', rel: 'noopener noreferrer' }, t('ui.entry.open_grafana', { port: gfPort }));

		function updateEntryLinks(host, tp, gp) {
			var h = host || lanHost || window.location.hostname || '';
			var tmP = String(tp || tmPort);
			var gfP = String(gp || gfPort);
			if (h) {
				tmLinkEl.href = 'http://' + h + ':' + tmP;
				gfLinkEl.href = 'http://' + h + ':' + gfP;
			}
			tmLinkEl.textContent = t('ui.entry.open_teslamate', { port: tmP });
			gfLinkEl.textContent = t('ui.entry.open_grafana', { port: gfP });
		}

		// ================================================================
		// 依赖自检条（有缺失直接明说，不假装可用）
		// ================================================================
		var depsBanner = E('div', {});
		if (depsData && depsData.ok && depsData.all_ready === false) {
			depsBanner = E('div', { 'class': 'alert-message warning', style: 'margin-bottom:10px;' }, [
				E('p', { style: 'font-weight:bold;' }, t('deps.banner.title')),
				E('p', {}, textOrUnknown(depsData.missing_summary))
			]);
		}

		// ================================================================
		// 顶部统一告警红点 + 可展开告警列表 + Tab 4 Webhook 配置控件
		// ================================================================
		var alertPanelExpanded = false;
		var alertPillTextEl = E('span', {}, t('alert.header.loading'));
		var alertHeaderPill = E('button', {
			type: 'button',
			'class': 'tm-alert-pill',
			'data-alert-active': 'false',
			click: function() {
				alertPanelExpanded = !alertPanelExpanded;
				alertCenterPanel.style.display = alertPanelExpanded ? 'block' : 'none';
			}
		}, [
			E('span', { 'class': 'tm-alert-dot-ind' }),
			alertPillTextEl
		]);

		var alertCenterPanel = E('div', { 'class': 'tm-alert-center', style: 'display:none;' });
		var alertConfigStatusBox = E('div', { 'class': 'tm-result-slot' });
		var alertActionBox = E('div', { 'class': 'tm-result-slot' });
		var alertEnabledEl = E('input', { type: 'checkbox' });
		var alertTypeEl = E('select', { 'class': 'cbi-input-select' }, [
			E('option', { value: 'generic' }, t('alert.webhook.type_generic')),
			E('option', { value: 'wecom' }, t('alert.webhook.type_wecom')),
			E('option', { value: 'dingtalk' }, t('alert.webhook.type_dingtalk')),
			E('option', { value: 'telegram' }, t('alert.webhook.type_telegram')),
			E('option', { value: 'bark' }, t('alert.webhook.type_bark'))
		]);
		var alertFormatHintEl = E('p', { style: 'font-size:12px;color:#555;background:#f8f9fa;border:1px solid #e0e0e0;border-radius:4px;padding:8px 10px;margin:6px 0;' }, t('alert.webhook.format_generic'));
		var alertUrlEl = E('input', {
			type: 'password',
			'class': 'cbi-input-text',
			autocomplete: 'off',
			placeholder: t('alert.webhook.url_placeholder')
		});
		var alertClearUrlEl = E('input', { type: 'checkbox' });
		var alertSecretEl = E('input', {
			type: 'password',
			'class': 'cbi-input-text',
			autocomplete: 'off',
			placeholder: t('alert.webhook.secret_placeholder')
		});
		var alertClearSecretEl = E('input', { type: 'checkbox' });
		var alertTgChatEl = E('input', {
			type: 'text',
			'class': 'cbi-input-text',
			placeholder: t('alert.webhook.tg_chat_placeholder')
		});
		var alertTgRowEl = E('div', { 'class': 'tm-form-grid', style: 'display:none;' }, [
			E('div', { 'class': 'tm-field' }, [
				E('label', {}, t('alert.webhook.tg_chat_label')),
				alertTgChatEl
			])
		]);
		var alertCooldownEl = E('input', { type: 'number', 'class': 'cbi-input-text', min: '0.1', max: '24', step: '0.5', value: '6' });
		var alertDiskWarnEl = E('input', { type: 'number', 'class': 'cbi-input-text', min: '128', max: '1048576', step: '128', value: '2048' });

		function syncAlertTypeUi() {
			var tp = alertTypeEl.value || 'generic';
			var hintMap = {
				generic: t('alert.webhook.format_generic'),
				wecom: t('alert.webhook.format_wecom'),
				dingtalk: t('alert.webhook.format_dingtalk'),
				telegram: t('alert.webhook.format_telegram'),
				bark: t('alert.webhook.format_bark')
			};
			alertFormatHintEl.textContent = hintMap[tp] || hintMap.generic;
			alertTgRowEl.style.display = (tp === 'telegram') ? 'grid' : 'none';
		}
		alertTypeEl.addEventListener('change', syncAlertTypeUi);

		function renderAlertConfig(cfg) {
			cfg = cfg || {};
			alertEnabledEl.checked = !!cfg.enabled;
			if (cfg.type) alertTypeEl.value = cfg.type;
			if (cfg.cooldown_hours !== undefined && cfg.cooldown_hours !== null) {
				alertCooldownEl.value = String(cfg.cooldown_hours);
			}
			if (cfg.disk_warn_mb !== undefined && cfg.disk_warn_mb !== null) {
				alertDiskWarnEl.value = String(cfg.disk_warn_mb);
			}
			alertTgChatEl.value = cfg.telegram_chat_id ? String(cfg.telegram_chat_id) : '';
			syncAlertTypeUi();

			alertConfigStatusBox.innerHTML = '';
			var typeLabelMap = {
				generic: t('alert.webhook.type_generic'),
				wecom: t('alert.webhook.type_wecom'),
				dingtalk: t('alert.webhook.type_dingtalk'),
				telegram: t('alert.webhook.type_telegram'),
				bark: t('alert.webhook.type_bark')
			};
			var line1 = t('alert.webhook.status_line', {
				enabled: cfg.enabled ? t('alert.webhook.state_on') : t('alert.webhook.state_off'),
				type: typeLabelMap[cfg.type] || textOrUnknown(cfg.type),
				url: cfg.url_configured ? t('alert.webhook.configured') : t('alert.webhook.not_configured'),
				secret: cfg.secret_configured ? t('alert.webhook.configured') : t('alert.webhook.not_configured')
			});
			var nodes = [E('p', { style: 'margin:0;font-size:13px;font-weight:600;' }, line1)];
			if (cfg.last_send_status && cfg.last_send_status !== 'idle') {
				nodes.push(E('p', { style: 'margin:4px 0 0 0;font-size:12px;color:#555;' }, t('alert.webhook.last_send', {
					status: textOrUnknown(cfg.last_send_status),
					msg: textOrUnknown(cfg.last_send_message)
				})));
			}
			alertConfigStatusBox.appendChild(E('div', { 'class': 'alert-message notice' }, nodes));
		}

		function refreshAlertConfig() {
			return callAlertConfigGet().then(function(res) {
				if (res && res.ok && res.config) renderAlertConfig(res.config);
			}).catch(function() {});
		}

		function renderAlertStatus(res) {
			res = res || {};
			var list = Array.isArray(res.alerts) ? res.alerts : [];
			var active = !!res.alert_red_dot || list.length > 0;
			alertHeaderPill.setAttribute('data-alert-active', active ? 'true' : 'false');
			if (active) {
				alertHeaderPill.classList.add('is-active');
				alertPillTextEl.textContent = t('alert.header.active_pill', { count: list.length });
				alertCenterPanel.classList.add('is-active');
				alertPanelExpanded = true;
				alertCenterPanel.style.display = 'block';
			} else {
				alertHeaderPill.classList.remove('is-active');
				alertPillTextEl.textContent = t('alert.header.ok_pill');
				alertCenterPanel.classList.remove('is-active');
				alertCenterPanel.style.display = alertPanelExpanded ? 'block' : 'none';
			}

			alertCenterPanel.innerHTML = '';
			var headerRow = E('div', { style: 'display:flex;justify-content:space-between;align-items:center;flex-wrap:wrap;gap:8px;' }, [
				E('div', { style: 'font-weight:700;font-size:14px;' }, [
					t('alert.panel.title'),
					' · ',
					active ? t('alert.status.active', { count: list.length }) : t('alert.status.ok')
				]),
				E('div', { style: 'display:flex;gap:6px;flex-wrap:wrap;' }, [
					E('button', {
						type: 'button',
						'class': 'btn cbi-button',
						click: ui.createHandlerFn(this, function() { return refreshAlertStatus(); })
					}, t('alert.panel.refresh_btn')),
					E('button', {
						type: 'button',
						'class': 'btn cbi-button cbi-button-action',
						click: function() {
							switchTab('settings', false);
							window.setTimeout(function() {
								var el = document.getElementById('tm-alert-webhook-section');
								if (el && typeof el.scrollIntoView === 'function') el.scrollIntoView({ behavior: 'smooth', block: 'start' });
							}, 80);
						}
					}, t('alert.panel.config_btn'))
				])
			]);
			alertCenterPanel.appendChild(headerRow);

			if (list.length === 0) {
				alertCenterPanel.appendChild(E('p', { style: 'margin:8px 0 0 0;font-size:13px;color:#2e7d32;' }, t('alert.panel.empty')));
			} else {
				var ul = E('ul', { 'class': 'tm-alert-list' }, list.map(function(item) {
					var sev = String(item.severity || 'warning').toLowerCase();
					var sevCls = sev === 'error' ? 'tm-badge-err' : (sev === 'info' ? 'tm-badge-ok' : 'tm-badge-warn');
					var sevText = sev === 'error' ? t('alert.sev.error') : (sev === 'info' ? t('alert.sev.info') : t('alert.sev.warning'));
					var targetTab = item.tab || 'status';
					return E('li', { 'class': 'tm-alert-item' }, [
						E('div', { style: 'flex:1 1 260px;' }, [
							E('span', { 'class': sevCls, style: 'margin-right:6px;' }, sevText),
							E('strong', {}, textOrUnknown(item.title)),
							E('div', { style: 'font-size:12px;color:#555;margin-top:3px;' }, textOrUnknown(item.detail))
						]),
						E('button', {
							type: 'button',
							'class': 'btn cbi-button',
							click: function() { switchTab(targetTab, false); }
						}, t('alert.panel.goto_btn'))
					]);
				}));
				alertCenterPanel.appendChild(ul);
			}

			var metaParts = [t('alert.panel.meta', { fp: textOrUnknown(res.fingerprint || '-'), time: textOrUnknown(res.checked_at) })];
			if (res.cooldown_remaining && Number(res.cooldown_remaining) > 0) {
				metaParts.push(t('alert.panel.cooldown_tip', { mins: Math.max(1, Math.ceil(Number(res.cooldown_remaining) / 60)) }));
			}
			alertCenterPanel.appendChild(E('div', { style: 'margin-top:6px;font-size:11px;color:#666;' }, metaParts.join(' | ')));

			if (res.config) renderAlertConfig(res.config);
		}

		function refreshAlertStatus() {
			return callAlertStatus().then(function(res) {
				renderAlertStatus(res || {});
			}).catch(function() {
				alertPillTextEl.textContent = t('alert.badge.title');
			});
		}

		// ================================================================
		// Tab 1: 总览与状态（快速入口、容器、令牌状态、Fake-IP、日志）
		// ================================================================
		var containerBody = E('tbody', {});
		var statusTimeEl = E('span', {});
		var healthBadgeEl = E('span', {});
		var permAuditBox = E('div', { 'class': 'tm-result-slot', 'data-alert-signal': 'perm_600', 'data-alert-active': 'false' });

		function renderPermAudit(pa) {
			permAuditBox.innerHTML = '';
			if (!pa || pa.available === false) {
				permAuditBox.setAttribute('data-alert-active', 'false');
				permAuditBox.appendChild(E('div', { style: 'font-size:12px;color:#666;' }, [
					t('health.perm.label'),
					E('span', { 'class': 'tm-badge-warn' }, t('health.perm.status_unknown'))
				]));
				return;
			}
			var checkedCount = Number(pa.checked_count || 0);
			var failedCount = Number(pa.failed_count || 0);
			var hasAlert = !!pa.alert_red_dot || failedCount > 0;
			permAuditBox.setAttribute('data-alert-active', hasAlert ? 'true' : 'false');
			if (hasAlert) {
				var badItems = (Array.isArray(pa.items) ? pa.items : []).filter(function(it) { return it && it.ok === false; });
				var ul = E('ul', { style: 'margin:6px 0 0 18px;font-family:monospace;font-size:12px;' }, badItems.map(function(it) {
					return E('li', {}, t('health.perm.item_line', {
						path: textOrUnknown(it.path),
						actual: textOrUnknown(it.actual),
						expected: textOrUnknown(it.expected || '600'),
						fix: textOrUnknown(it.fix_cmd)
					}));
				}));
				permAuditBox.appendChild(E('div', { 'class': 'alert-message warning', style: 'margin-top:8px;' }, [
					E('p', { style: 'font-weight:bold;color:#c62828;' }, [
						E('span', { 'class': 'tm-alert-dot', style: 'display:inline-block;width:8px;height:8px;border-radius:50%;background:#c62828;margin-right:6px;vertical-align:middle;' }),
						t('health.perm.label'),
						t('health.perm.status_alert', { failed: failedCount, count: checkedCount })
					]),
					E('p', { style: 'margin-top:4px;font-size:12px;' }, t('health.perm.alert_title')),
					ul
				]));
			} else if (checkedCount === 0) {
				permAuditBox.appendChild(E('div', { style: 'font-size:12px;color:#666;margin-top:6px;' }, [
					t('health.perm.label'),
					E('span', { 'class': 'tm-badge-warn' }, t('health.perm.status_empty'))
				]));
			} else {
				permAuditBox.appendChild(E('div', { style: 'font-size:12px;color:#2e7d32;margin-top:6px;' }, [
					t('health.perm.label'),
					E('span', { 'class': 'tm-badge-ok' }, t('health.perm.status_ok', { count: checkedCount }))
				]));
			}
		}

		function renderContainers(st) {
			updateToolVersionBadge(st);
			if (typeof updatePageStale === 'function') updatePageStale(st);
			var list = Array.isArray(st.containers) ? st.containers : [];
			var rows = list.map(function(c) {
				var statusColor = c.running ? '#2e7d32' : '#c62828';
				if (c.status === '未知') statusColor = '#666';
				return E('tr', { 'class': 'tr' }, [
					E('td', { 'class': 'td' }, textOrUnknown(c.service)),
					E('td', { 'class': 'td' }, textOrUnknown(c.name)),
					E('td', { 'class': 'td', style: 'font-weight:bold;color:' + statusColor }, textOrUnknown(c.status)),
					E('td', { 'class': 'td' }, textOrUnknown(c.image)),
					E('td', { 'class': 'td' }, textOrUnknown(c.version))
				]);
			});
			if (rows.length === 0) {
				rows.push(E('tr', { 'class': 'tr' }, [
					E('td', { 'class': 'td', colspan: '5' }, t('health.containers.empty'))
				]));
			}
			containerBody.innerHTML = '';
			rows.forEach(function(r) { containerBody.appendChild(r); });
			statusTimeEl.innerHTML = '';
			statusTimeEl.appendChild(makeTimestampBadge(st.checked_at));
			healthBadgeEl.textContent = t('health.containers.check_label', { status: localizeBackendText(st.health_check) });
			renderPermAudit(st.perm_audit);
			if (st.teslamate_port || st.grafana_port) {
				updateEntryLinks(st.lan_ip || lanHost, st.teslamate_port || tmPort, st.grafana_port || gfPort);
			}
		}
		renderContainers(statusData);

		// 令牌状态卡片
		var tokenTimeEl = E('span', {});
		var tokenResultBox = E('div', { 'class': 'tm-result-slot' });
		function renderTokenStatus(res) {
			res = res || {};
			tokenTimeEl.innerHTML = '';
			tokenTimeEl.appendChild(makeTimestampBadge(res.checked_at));
			tokenResultBox.innerHTML = '';
			var badgeCls = 'tm-badge-warn';
			if (res.status === 'valid') badgeCls = 'tm-badge-ok';
			else if (res.status === 'invalid' || res.status === 'missing') badgeCls = 'tm-badge-err';

			tokenResultBox.appendChild(E('div', { 'class': res.expiring_soon || res.status === 'invalid' || res.status === 'missing' ? 'alert-message warning' : 'alert-message notice' }, [
				E('p', {}, [
					t('health.token.current_label'),
					E('span', { 'class': badgeCls }, localizeBackendText(res.status_label)),
					t('health.token.meta_line', { count: textOrUnknown(res.token_count), updated: textOrUnknown(res.last_updated) })
				]),
				E('p', { style: 'margin-top:4px;' }, localizeBackendText(res.summary))
			]));
		}
		renderTokenStatus(tokenData);

		// Fake-IP 检测与 Nikki 白名单一键复制（修复 HTTP LAN 与移动端剪贴板受限问题 + 降级手动复制）
		var fakeipResultBox = E('div', { 'class': 'tm-result-slot', style: 'color:#555;' }, t('health.fakeip.hint'));
		var fakeipTimeEl = E('span', {});
		var nikkiPlainText = '+.tesla.cn\n+.tesla.com\n+.teslamotors.com\nauth.tesla.cn\nauth.tesla.com\nowner-api.teslamotors.com';
		var nikkiSnippetEl = E('textarea', {
			readonly: 'readonly',
			rows: '7',
			style: 'width:100%;font-family:monospace;font-size:12px;background:#f8f9fa;border:1px solid #ccc;padding:8px;box-sizing:border-box;margin-top:6px;'
		}, DEFAULT_NIKKI_WHITELIST);
		var nikkiCopyTipEl = E('span', { style: 'font-size:12px;color:#555;' }, t('fakeip.whitelist.notice'));

		// Docker 空间占用与悬空镜像安全清理（仅 docker image prune -f，绝不碰 volume）
		var dockerDiskTimeEl = E('span', {});
		var dockerDiskSummaryEl = E('p', { style: 'font-size:13px;color:#333;margin:6px 0;' }, t('health.docker.loading'));
		var dockerDiskBody = E('tbody', {});
		var dockerPruneTaskBox = E('div', { 'class': 'tm-result-slot' });

		function renderDockerDisk(res) {
			res = res || {};
			dockerDiskTimeEl.innerHTML = '';
			dockerDiskTimeEl.appendChild(makeTimestampBadge(res.checked_at));
			dockerDiskBody.innerHTML = '';
			if (!res.ok || res.docker_available === false) {
				dockerDiskSummaryEl.textContent = t('health.docker.unavailable', { err: textOrUnknown(res.error) });
				dockerDiskBody.appendChild(E('tr', { 'class': 'tr' }, [
					E('td', { 'class': 'td', colspan: '5' }, t('health.docker.empty'))
				]));
				return;
			}
			var snap = res.snapshot || {};
			var items = Array.isArray(snap.items) ? snap.items : [];
			dockerDiskSummaryEl.textContent = t('health.docker.dangling_summary', {
				dangling: textOrUnknown(snap.dangling_images_count),
				images: textOrUnknown(snap.images_size),
				reclaim: textOrUnknown(snap.images_reclaimable),
				volumes: textOrUnknown(snap.volumes_size)
			});
			if (items.length === 0) {
				dockerDiskBody.appendChild(E('tr', { 'class': 'tr' }, [
					E('td', { 'class': 'td', colspan: '5' }, t('health.docker.empty'))
				]));
				return;
			}
			items.forEach(function(it) {
				dockerDiskBody.appendChild(E('tr', { 'class': 'tr' }, [
					E('td', { 'class': 'td' }, textOrUnknown(it.type)),
					E('td', { 'class': 'td' }, textOrUnknown(it.total)),
					E('td', { 'class': 'td' }, textOrUnknown(it.active)),
					E('td', { 'class': 'td' }, textOrUnknown(it.size)),
					E('td', { 'class': 'td' }, textOrUnknown(it.reclaimable))
				]));
			});
		}

		function refreshDockerDisk() {
			return callDockerDisk().then(function(res) {
				renderDockerDisk(res || {});
			}).catch(function(err) {
				renderDockerDisk({ ok: false, docker_available: false, error: String(err) });
			});
		}

		function renderDockerPruneComparison(finalRes) {
			if (!finalRes || !finalRes.result || !finalRes.result.before || !finalRes.result.after) return;
			var bef = finalRes.result.before;
			var aft = finalRes.result.after;
			dockerPruneTaskBox.appendChild(E('div', { 'class': 'alert-message notice', style: 'margin-top:8px;' }, [
				E('p', { style: 'font-weight:bold;' }, t('health.docker.compare_title')),
				E('p', { style: 'font-size:13px;' }, t('health.docker.compare_before', {
					dangling: textOrUnknown(bef.dangling_images_count),
					images: textOrUnknown(bef.images_size),
					reclaim: textOrUnknown(bef.images_reclaimable)
				})),
				E('p', { style: 'font-size:13px;' }, t('health.docker.compare_after', {
					dangling: textOrUnknown(aft.dangling_images_count),
					images: textOrUnknown(aft.images_size),
					reclaim: textOrUnknown(aft.images_reclaimable)
				})),
				E('p', { style: 'font-size:13px;font-weight:bold;color:#2e7d32;' }, t('health.docker.compare_reclaimed', {
					reclaimed: textOrUnknown(finalRes.result.reclaimed_space)
				}))
			]));
		}

		function openDockerPruneModal() {
			var ack = E('input', { type: 'checkbox', style: 'margin-right:6px;' });
			var confirmInput = E('input', { type: 'text', 'class': 'cbi-input-text', style: 'width:100%;margin-top:6px;', placeholder: t('health.docker.modal_input_placeholder') });
			var errEl = E('p', { style: 'color:#c62828;font-size:12px;margin-top:6px;' }, '');

			ui.showModal(t('health.docker.modal_title'), [
				E('div', { 'class': 'alert-message warning' }, t('health.docker.modal_warn')),
				E('p', { style: 'font-family:monospace;font-size:12px;background:#f5f5f5;padding:6px 8px;border-radius:4px;' }, t('health.docker.modal_cmd')),
				E('label', { style: 'display:block;margin-top:8px;cursor:pointer;' }, [ack, t('health.docker.modal_ack')]),
				E('div', { style: 'margin-top:8px;' }, [E('label', {}, t('health.docker.modal_input_label')), confirmInput]),
				errEl,
				E('div', { 'class': 'right', style: 'margin-top:12px;display:flex;gap:8px;justify-content:flex-end;flex-wrap:wrap;' }, [
					E('button', { 'class': 'btn', click: ui.hideModal }, t('ui.common.cancel')),
					E('button', {
						'class': 'btn cbi-button-negative',
						click: ui.createHandlerFn(this, function() {
							if (!ack.checked) {
								errEl.textContent = t('health.docker.modal_err_unchecked');
								return;
							}
							if (confirmInput.value.trim() !== 'PRUNE') {
								errEl.textContent = t('health.docker.modal_err_mismatch');
								return;
							}
							return callDockerPruneImages('PRUNE_IMAGES').then(function(res) {
								res = res || {};
								if (!res.ok || !res.task_id) {
									errEl.textContent = t('health.docker.start_failed', { err: textOrUnknown(res.error) });
									return;
								}
								ui.hideModal();
								startTaskPolling(res.task_id, dockerPruneTaskBox, function(ok, finalRes) {
									if (ok) {
										renderDockerPruneComparison(finalRes);
									}
									refreshDockerDisk();
								});
							});
						})
					}, t('health.docker.modal_confirm_btn'))
				])
			]);
		}

		// 脱敏诊断包（预览清单 + 生成下载 + 一键复制脱敏排障摘要纯文本）
		var diagPreviewBox = E('div', { 'class': 'tm-result-slot', style: 'color:#555;' }, t('ui.diag.preview_hint'));
		var diagTaskBox = E('div', { 'class': 'tm-result-slot' });
		var diagSummaryTipEl = E('span', { style: 'font-size:12px;color:#555;' }, t('health.diag.summary_hint'));
		var diagSummaryTa = E('textarea', {
			readonly: 'readonly',
			rows: '10',
			style: 'width:100%;font-family:monospace;font-size:12px;background:#f8f9fa;border:1px solid #ccc;padding:8px;box-sizing:border-box;margin-top:6px;display:none;'
		}, '');
		var diagSummaryCopyAgainBtn = E('button', {
			type: 'button',
			'class': 'btn cbi-button',
			style: 'display:none;',
			click: function(ev) {
				if (ev && ev.preventDefault) ev.preventDefault();
				copyTextSafe(diagSummaryTa.value, diagSummaryTipEl, diagSummaryTa);
			}
		}, t('health.diag.copy_again_btn'));

		// 日志尾部
		var logServiceSelect = E('select', { 'class': 'cbi-input-select' }, [
			E('option', { value: 'teslamate' }, t('ui.logs.svc_teslamate')),
			E('option', { value: 'grafana' }, t('ui.logs.svc_grafana')),
			E('option', { value: 'database' }, t('ui.logs.svc_database')),
			E('option', { value: 'mosquitto' }, t('ui.logs.svc_mosquitto'))
		]);
		var logLinesSelect = E('select', { 'class': 'cbi-input-select' }, [
			E('option', { value: '50' }, t('ui.logs.lines_50')),
			E('option', { value: '100' }, t('ui.logs.lines_100')),
			E('option', { value: '200' }, t('ui.logs.lines_200'))
		]);
		var logTimeEl = E('span', {});
		var logPre = E('pre', { 'class': 'tm-log-pre' }, t('ui.logs.empty_hint'));

		var tabStatusPane = E('div', { 'class': 'tm-tab-pane active', 'data-tab': 'status' }, [
			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, [t('health.containers.section_title'), statusTimeEl]),
				E('div', { 'class': 'tm-actions' }, [
					tmLinkEl,
					gfLinkEl,
					E('button', {
						'class': 'btn cbi-button',
						click: ui.createHandlerFn(this, function() {
							return callStatus().then(function(res) { renderContainers(res || {}); });
						})
					}, t('containers.action.refresh')),
					E('span', { style: 'font-size:13px;' }, [healthBadgeEl])
				]),
				E('div', { 'class': 'tm-table-wrap' }, [
					E('table', { 'class': 'table' }, [
						E('thead', {}, E('tr', { 'class': 'tr table-titles' }, [
							E('th', { 'class': 'th' }, t('containers.col.service')),
							E('th', { 'class': 'th' }, t('containers.col.name')),
							E('th', { 'class': 'th' }, t('containers.col.status')),
							E('th', { 'class': 'th' }, t('health.containers.col_image')),
							E('th', { 'class': 'th' }, t('health.containers.col_version'))
						])),
						containerBody
					])
				]),
				permAuditBox
			]),

			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, [t('health.token.section_title'), tokenTimeEl]),
				E('div', { 'class': 'tm-actions' }, [
					E('button', {
						'class': 'btn cbi-button',
						click: ui.createHandlerFn(this, function() {
							return callTokenStatus().then(function(res) { renderTokenStatus(res || {}); });
						})
					}, t('token.action.check'))
				]),
				tokenResultBox
			]),

			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, [t('health.fakeip.section_title'), fakeipTimeEl]),
				E('div', { 'class': 'tm-actions' }, [
					E('button', {
						'class': 'btn cbi-button',
						click: ui.createHandlerFn(this, function() {
							return callFakeipCheck().then(function(res) {
								res = res || {};
								fakeipTimeEl.innerHTML = '';
								fakeipTimeEl.appendChild(makeTimestampBadge(res.checked_at));
								fakeipResultBox.innerHTML = '';
								if (!res.ok) {
									fakeipResultBox.appendChild(E('div', { 'class': 'alert-message warning' }, t('health.fakeip.failed', { err: textOrUnknown(res.error) })));
									return;
								}
								var items = Array.isArray(res.results) ? res.results : [];
								var tblRows = items.map(function(it) {
									return E('tr', { 'class': 'tr' }, [
										E('td', { 'class': 'td' }, textOrUnknown(it.domain)),
										E('td', { 'class': 'td' }, textOrUnknown(it.ips)),
										E('td', { 'class': 'td' }, it.fakeip_hijacked === 'true' ? t('health.fakeip.hijacked') : (it.fakeip_hijacked === 'false' ? t('health.fakeip.normal') : t('ui.common.unknown'))),
										E('td', { 'class': 'td' }, textOrUnknown(it.https_probe))
									]);
								});
								fakeipResultBox.appendChild(E('p', { style: 'font-weight:bold;' }, textOrUnknown(res.summary)));
								fakeipResultBox.appendChild(E('div', { 'class': 'tm-table-wrap' }, [
									E('table', { 'class': 'table' }, [
										E('thead', {}, E('tr', { 'class': 'tr table-titles' }, [
											E('th', { 'class': 'th' }, t('health.fakeip.col_domain')),
											E('th', { 'class': 'th' }, t('health.fakeip.col_ips')),
											E('th', { 'class': 'th' }, t('health.fakeip.col_verdict')),
											E('th', { 'class': 'th' }, t('health.fakeip.col_https'))
										])),
										E('tbody', {}, tblRows)
									])
								]));
								if (res.guides) {
									fakeipResultBox.appendChild(E('div', { 'class': 'alert-message notice', style: 'margin-top:8px;' }, [
										E('p', {}, textOrUnknown(res.guides.nikki_openclash)),
										E('p', {}, textOrUnknown(res.guides.passwall))
									]));
								}
								if (res.whitelist_snippets && res.whitelist_snippets.nikki_yaml) {
									nikkiSnippetEl.value = res.whitelist_snippets.nikki_yaml;
								}
								if (res.whitelist_snippets && res.whitelist_snippets.nikki_plain) {
									nikkiPlainText = res.whitelist_snippets.nikki_plain;
								}
							});
						})
					}, t('fakeip.action.check')),
					E('button', {
						type: 'button',
						'class': 'btn cbi-button cbi-button-action',
						click: function(ev) {
							if (ev && ev.preventDefault) ev.preventDefault();
							copyTextSafe(nikkiSnippetEl.value, nikkiCopyTipEl, nikkiSnippetEl);
						}
					}, t('fakeip.whitelist.copy')),
					E('button', {
						type: 'button',
						'class': 'btn cbi-button',
						click: function(ev) {
							if (ev && ev.preventDefault) ev.preventDefault();
							copyTextSafe(nikkiPlainText, nikkiCopyTipEl, nikkiSnippetEl);
						}
					}, t('health.fakeip.copy_plain'))
				]),
				fakeipResultBox,
				E('div', { 'class': 'tm-guide-card', style: 'margin-top:10px;' }, [
					E('div', { style: 'display:flex;justify-content:space-between;align-items:center;flex-wrap:wrap;gap:6px;' }, [
						E('strong', {}, t('health.fakeip.whitelist_title')),
						nikkiCopyTipEl
					]),
					nikkiSnippetEl
				])
			]),

			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, [t('health.docker.section_title'), dockerDiskTimeEl]),
				E('p', { style: 'font-size:13px;color:#555;' }, t('health.docker.safety_note')),
				dockerDiskSummaryEl,
				E('div', { 'class': 'tm-actions' }, [
					E('button', {
						'class': 'btn cbi-button',
						click: ui.createHandlerFn(this, function() { return refreshDockerDisk(); })
					}, t('health.docker.refresh_btn'))
				]),
				E('div', { 'class': 'tm-table-wrap' }, [
					E('table', { 'class': 'table' }, [
						E('thead', {}, E('tr', { 'class': 'tr table-titles' }, [
							E('th', { 'class': 'th' }, t('health.docker.col_type')),
							E('th', { 'class': 'th' }, t('health.docker.col_total')),
							E('th', { 'class': 'th' }, t('health.docker.col_active')),
							E('th', { 'class': 'th' }, t('health.docker.col_size')),
							E('th', { 'class': 'th' }, t('health.docker.col_reclaimable'))
						])),
						dockerDiskBody
					])
				]),
				E('div', { 'class': 'tm-danger-row' }, [
					E('button', {
						type: 'button',
						'class': 'btn cbi-button cbi-button-negative',
						click: function() { openDockerPruneModal(); }
					}, t('health.docker.prune_btn'))
				]),
				dockerPruneTaskBox
			]),

			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, t('diag.section.title')),
				E('p', { style: 'font-size:13px;color:#555;' }, t('ui.diag.desc')),
				E('div', { 'class': 'tm-actions' }, [
					E('button', {
						'class': 'btn cbi-button cbi-button-action',
						click: ui.createHandlerFn(this, function() {
							diagSummaryTipEl.textContent = t('health.diag.summary_loading');
							diagSummaryTipEl.style.color = '#555';
							return callDiagSummary().then(function(res) {
								res = res || {};
								if (!res.ok || !res.summary_text) {
									diagSummaryTipEl.textContent = t('health.diag.summary_failed', { err: textOrUnknown(res.error) });
									diagSummaryTipEl.style.color = '#c62828';
									return;
								}
								diagSummaryTa.value = res.summary_text;
								diagSummaryTa.style.display = 'block';
								diagSummaryCopyAgainBtn.style.display = 'inline-flex';
								copyTextSafe(res.summary_text, diagSummaryTipEl, diagSummaryTa);
							});
						})
					}, t('health.diag.copy_summary_btn')),
					diagSummaryCopyAgainBtn,
					E('button', {
						'class': 'btn cbi-button',
						click: ui.createHandlerFn(this, function() {
							return callDiagPreview().then(function(res) {
								res = res || {};
								diagPreviewBox.innerHTML = '';
								if (!res.ok) {
									diagPreviewBox.appendChild(E('div', { 'class': 'alert-message warning' }, t('ui.diag.preview_failed', { err: textOrUnknown(res.error) })));
									return;
								}
								var inc = Array.isArray(res.included_items) ? res.included_items : [];
								var exc = Array.isArray(res.excluded_items) ? res.excluded_items : [];
								var rules = Array.isArray(res.redaction_rules) ? res.redaction_rules : [];
								diagPreviewBox.appendChild(E('div', { 'class': 'tm-guide-card' }, [
									E('p', { style: 'font-weight:bold;color:#1565c0;' }, textOrUnknown(res.audience_note)),
									E('p', { style: 'font-weight:bold;margin-top:8px;' }, t('ui.diag.included_title')),
									E('ul', {}, inc.map(function(x) { return E('li', { style: 'font-size:12px;' }, x); })),
									E('p', { style: 'font-weight:bold;margin-top:8px;color:#2e7d32;' }, t('ui.diag.excluded_title')),
									E('ul', {}, exc.map(function(x) { return E('li', { style: 'font-size:12px;' }, x); })),
									E('p', { style: 'font-weight:bold;margin-top:8px;' }, t('ui.diag.rules_title')),
									E('ul', {}, rules.map(function(x) { return E('li', { style: 'font-size:12px;' }, x); }))
								]));
							});
						})
					}, t('diag.action.preview')),
					E('button', {
						'class': 'btn cbi-button cbi-button-apply',
						click: ui.createHandlerFn(this, function() {
							return callDiagGenerate().then(function(res) {
								res = res || {};
								if (!res.ok || !res.task_id) {
									diagTaskBox.innerHTML = '';
									diagTaskBox.appendChild(E('div', { 'class': 'alert-message warning' }, t('ui.diag.start_failed', { err: textOrUnknown(res.error) })));
									return;
								}
								startTaskPolling(res.task_id, diagTaskBox, function(ok, finalRes) {
									if (ok && finalRes && finalRes.result && finalRes.result.file) {
										var df = finalRes.result.file;
										var dlUrl = '/cgi-bin/teslamate-transfer?action=download_diag&file=' + encodeURIComponent(df);
										diagTaskBox.appendChild(E('div', { 'class': 'tm-actions', style: 'margin-top:8px;' }, [
											E('a', { 'class': 'btn cbi-button cbi-button-action', href: dlUrl }, t('ui.diag.download_btn', { file: df, size: formatBytes(finalRes.result.size_bytes) })),
											E('span', { style: 'font-size:12px;color:#555;' }, 'SHA256: ' + textOrUnknown(finalRes.result.sha256))
										]));
									}
								});
							});
						})
					}, t('diag.action.generate'))
				]),
				diagPreviewBox,
				E('div', { 'class': 'tm-guide-card', style: 'margin-top:10px;' }, [
					E('div', { style: 'display:flex;justify-content:space-between;align-items:center;flex-wrap:wrap;gap:6px;' }, [
						E('strong', {}, t('health.diag.summary_title')),
						diagSummaryTipEl
					]),
					diagSummaryTa
				]),
				diagTaskBox
			]),

			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, [t('ui.logs.section_title'), logTimeEl]),
				E('div', { 'class': 'tm-actions' }, [
					logServiceSelect,
					logLinesSelect,
					E('button', {
						'class': 'btn cbi-button',
						click: ui.createHandlerFn(this, function() {
							var svc = logServiceSelect.value;
							var lines = parseInt(logLinesSelect.value, 10) || 50;
							return callGetLogs(svc, lines).then(function(res) {
								res = res || {};
								logTimeEl.innerHTML = '';
								logTimeEl.appendChild(makeTimestampBadge(res.checked_at));
								logPre.textContent = res.ok ? textOrUnknown(res.logs) : t('ui.logs.read_failed', { err: textOrUnknown(res.error) });
							});
						})
					}, t('logs.action.refresh'))
				]),
				logPre
			])
		]);

		// ================================================================
		// Tab 2: 备份与定时（立即备份异步轮询 + 定时 cron + 7/4/3保留 + 星标锁定 + Dry-run预览 + 验真红标）
		// ================================================================
		var backupTaskBox = E('div', { 'class': 'tm-result-slot', style: 'color:#555;' }, t('backup.manual.hint'));
		var backupAlertBox = E('div', {});
		var backupListBody = E('tbody', {});
		var backupListTimeEl = E('span', {});
		var backupMetaLine = E('p', { style: 'font-size:13px;color:#555;margin-bottom:4px;' });
		var backupPolicyLine = E('p', { style: 'font-size:12px;color:#666;margin-top:0;' });
		var backupPruneBox = E('div', { 'class': 'tm-result-slot' });

		function formatNextPrune(np) {
			if (!np || !np.cron_active) return t('backup.prune.next_disabled');
			var hh = String(np.hour != null ? np.hour : '3');
			var mm = String(np.minute != null ? np.minute : '30');
			if (hh.length === 1) hh = '0' + hh;
			if (mm.length === 1) mm = '0' + mm;
			var timeStr = hh + ':' + mm;
			var wd = String(np.weekday || '*');
			if (wd === '*') return t('backup.prune.next_daily', { time: timeStr });
			var wdMap = {
				'0': t('backup.schedule.opt_sun'),
				'1': t('backup.schedule.opt_mon'),
				'3': t('backup.schedule.opt_wed'),
				'6': t('backup.schedule.opt_sat')
			};
			return t('backup.prune.next_weekly', { weekday: wdMap[wd] || wd, time: timeStr });
		}

		function openDeleteBackupModal(filename) {
			var ackCheck = E('input', { type: 'checkbox', style: 'margin-right:6px;' });
			var nameInput = E('input', { type: 'text', 'class': 'cbi-input-text', style: 'width:100%;margin-top:6px;', placeholder: t('backup.delete.input_placeholder', { file: filename }) });
			var errMsg = E('p', { style: 'color:#c62828;font-size:12px;margin-top:6px;' }, '');

			ui.showModal(t('backup.delete.confirm_title'), [
				E('p', {}, t('backup.delete.warn_desc')),
				E('p', { style: 'font-weight:bold;color:#c62828;' }, filename),
				E('label', { style: 'display:block;margin-top:10px;cursor:pointer;' }, [
					ackCheck,
					t('backup.delete.ack_label')
				]),
				E('div', { style: 'margin-top:8px;' }, [
					E('label', {}, t('backup.delete.input_label')),
					nameInput
				]),
				errMsg,
				E('div', { 'class': 'right', style: 'margin-top:12px;display:flex;gap:8px;justify-content:flex-end;' }, [
					E('button', { 'class': 'btn', click: ui.hideModal }, t('ui.common.cancel')),
					E('button', {
						'class': 'btn cbi-button-negative',
						click: ui.createHandlerFn(this, function() {
							if (!ackCheck.checked) {
								errMsg.textContent = t('backup.delete.err_unchecked');
								return;
							}
							if (nameInput.value.trim() !== filename) {
								errMsg.textContent = t('backup.delete.err_mismatch');
								return;
							}
							return callBackupDelete(filename, nameInput.value.trim(), 'DELETE').then(function(res) {
								res = res || {};
								if (!res.ok) {
									errMsg.textContent = t('backup.delete.failed', { err: textOrUnknown(res.error) });
									return;
								}
								ui.hideModal();
								refreshBackupList();
							});
						})
					}, t('backup.delete.action'))
				])
			]);
		}

		function renderBackupList(res) {
			res = res || {};
			backupListTimeEl.innerHTML = '';
			backupListTimeEl.appendChild(makeTimestampBadge(res.checked_at));

			// 备份/验真失败红标提醒（消费标准化 backup-status.json，供 告警引擎 复用）
			backupAlertBox.innerHTML = '';
			var lastSt = res.last_backup_status;
			if (lastSt && (lastSt.status === 'failed' || lastSt.alert_active === true)) {
				backupAlertBox.appendChild(E('div', {
					'class': 'alert-message error',
					style: 'border-left:4px solid #c62828;background:#ffebee;color:#b71c1c;margin-bottom:10px;'
				}, [
					E('strong', {}, t('backup.verify.alert_title')),
					E('div', { style: 'font-size:12px;margin-top:4px;' }, t('backup.verify.alert_detail', {
						time: textOrUnknown(lastSt.updated_at),
						code: textOrUnknown(lastSt.code),
						msg: textOrUnknown(lastSt.message)
					}))
				]));
			}

			backupMetaLine.textContent = t('backup.list.meta_summary', {
				dir: textOrUnknown(res.backup_dir),
				used: formatBytes(res.total_bytes || 0),
				free: textOrUnknown(res.free_mb),
				lock: res.backup_locked ? t('backup.list.lock_busy') : t('backup.list.lock_idle'),
				total: textOrUnknown(res.total)
			});
			var pol = res.retention_policy || { daily: 7, weekly: 4, monthly: 3 };
			backupPolicyLine.textContent = t('backup.list.policy_line', {
				daily: pol.daily != null ? pol.daily : 7,
				weekly: pol.weekly != null ? pol.weekly : 4,
				monthly: pol.monthly != null ? pol.monthly : 3,
				next: formatNextPrune(res.next_prune)
			});

			var items = Array.isArray(res.items) ? res.items : [];
			backupListBody.innerHTML = '';
			if (items.length === 0) {
				backupListBody.appendChild(E('tr', { 'class': 'tr' }, [
					E('td', { 'class': 'td', colspan: '5' }, t('backup.list.empty'))
				]));
				return;
			}
			items.forEach(function(it) {
				var nameCell = [E('span', {}, textOrUnknown(it.name))];
				if (it.tag === 'pre-upgrade') {
					nameCell.push(E('span', { style: 'margin-left:6px;padding:1px 6px;border-radius:3px;font-size:11px;background:#e3f2fd;color:#1565c0;' }, t('backup.list.tag_preupgrade')));
				}
				if (it.source_legacy) {
					nameCell.push(E('span', { style: 'margin-left:6px;padding:1px 6px;border-radius:3px;font-size:11px;background:#f3e5f5;color:#6a1b9a;' }, t('backup.list.source_legacy')));
				} else if (it.source === 'auto') {
					nameCell.push(E('span', { style: 'margin-left:6px;padding:1px 6px;border-radius:3px;font-size:11px;background:#e8f5e9;color:#2e7d32;' }, t('backup.list.source_auto')));
				} else {
					nameCell.push(E('span', { style: 'margin-left:6px;padding:1px 6px;border-radius:3px;font-size:11px;background:#eceff1;color:#37474f;' }, t('backup.list.source_manual')));
				}
				if (it.is_old) {
					nameCell.push(E('span', { 'class': 'tm-badge-old', title: textOrUnknown(it.old_reason) }, t('backup.list.old_badge')));
				}
				if (it.will_prune) {
					nameCell.push(E('span', { style: 'margin-left:6px;padding:1px 6px;border-radius:3px;font-size:11px;background:#fff3e0;color:#e65100;' }, t('backup.list.will_prune_badge')));
				}

				var verifyEl;
				if (it.verified === 'ok') {
					verifyEl = E('span', { style: 'color:#2e7d32;font-weight:500;' }, t('backup.verify.ok'));
				} else if (it.verified === 'failed') {
					verifyEl = E('span', { style: 'color:#c62828;font-weight:bold;' }, t('backup.verify.failed'));
				} else {
					verifyEl = E('span', { style: 'color:#757575;' }, t('backup.verify.unknown'));
				}

				var pinBtn = E('button', {
					'class': 'btn cbi-button',
					style: it.pinned ? 'background:#fff8e1;border-color:#fbc02d;color:#f57f17;margin-right:6px;' : 'margin-right:6px;',
					click: ui.createHandlerFn(this, function() {
						var nextPin = it.pinned ? '0' : '1';
						return callBackupPin(it.name, nextPin).then(function(pinRes) {
							pinRes = pinRes || {};
							if (!pinRes.ok) {
								backupPruneBox.innerHTML = '';
								backupPruneBox.appendChild(E('div', { 'class': 'alert-message warning' }, t('backup.pin.failed', { err: textOrUnknown(pinRes.error) })));
								return;
							}
							return refreshBackupList();
						});
					})
				}, it.pinned ? t('backup.pin.locked_btn') : t('backup.pin.unlocked_btn'));

				var delBtnAttrs = {
					'class': 'btn cbi-button cbi-button-negative tm-row-danger',
					click: function() { if (!it.pinned) openDeleteBackupModal(it.name); }
				};
				if (it.pinned) {
					delBtnAttrs.disabled = 'disabled';
					delBtnAttrs.title = t('backup.delete.pinned_disabled');
				}

				backupListBody.appendChild(E('tr', { 'class': 'tr' }, [
					E('td', { 'class': 'td' }, nameCell),
					E('td', { 'class': 'td' }, textOrUnknown(it.created_at)),
					E('td', { 'class': 'td' }, formatBytes(it.size_bytes)),
					E('td', { 'class': 'td' }, [
						E('span', {}, (it.has_sha256 ? t('backup.list.sha_ok') : t('backup.list.sha_none')) + ' / PG ' + textOrUnknown(it.postgres_version) + ' / '),
						verifyEl
					]),
					E('td', { 'class': 'td' }, [
						E('div', { 'class': 'tm-row-actions' }, [
							pinBtn,
							E('button', delBtnAttrs, t('backup.delete.btn'))
						])
					])
				]));
			});
		}

		function refreshBackupList() {
			return callBackupList().then(function(res) { renderBackupList(res || {}); });
		}
		backupListBody.appendChild(E('tr', { 'class': 'tr' }, [
			E('td', { 'class': 'td', colspan: '5' }, t('ui.tab.loading'))
		]));

		// 定时备份表单
		var cronEnabledEl = E('select', { 'class': 'cbi-input-select' }, [
			E('option', { value: '0' }, t('backup.schedule.disable')),
			E('option', { value: '1' }, t('backup.schedule.enable'))
		]);
		var cronWeekdayEl = E('select', { 'class': 'cbi-input-select' }, [
			E('option', { value: '*' }, t('backup.schedule.opt_daily')),
			E('option', { value: '0' }, t('backup.schedule.opt_sun')),
			E('option', { value: '1' }, t('backup.schedule.opt_mon')),
			E('option', { value: '3' }, t('backup.schedule.opt_wed')),
			E('option', { value: '6' }, t('backup.schedule.opt_sat'))
		]);
		var cronHourEl = E('input', { type: 'number', min: '0', max: '23', value: '3' });
		var cronMinEl = E('input', { type: 'number', min: '0', max: '59', value: '30' });
		var cronKeepEl = E('input', { type: 'number', min: '1', max: '90', value: '7' });
		var cronResultBox = E('div', { 'class': 'tm-result-slot' });

		function renderSchedStatus(sd) {
			sd = sd || {};
			if (sd.enabled !== undefined) cronEnabledEl.value = sd.enabled ? '1' : '0';
			if (sd.weekday !== undefined && sd.weekday !== null) cronWeekdayEl.value = String(sd.weekday || '*');
			if (sd.hour !== undefined && sd.hour !== null) cronHourEl.value = String(sd.hour);
			if (sd.minute !== undefined && sd.minute !== null) cronMinEl.value = String(sd.minute);
			if (sd.keep_count !== undefined && sd.keep_count !== null) cronKeepEl.value = String(sd.keep_count);
			cronResultBox.innerHTML = '';
			if (sd.cron_available === false) {
				cronResultBox.appendChild(E('div', { 'class': 'alert-message warning' }, t('backup.schedule.no_cron')));
				return;
			}
			cronResultBox.appendChild(E('p', { style: 'font-size:13px;color:#555;' },
				t('backup.schedule.status_line', {
					state: sd.cron_active ? t('backup.schedule.status_active') : t('backup.schedule.status_inactive')
				}) + (sd.message ? (' — ' + sd.message) : '')
			));
		}

		// 加密迁移包状态与控件（供懒加载与任务恢复共用）
		var bundleExpTaskBox = E('div', { 'class': 'tm-result-slot' });
		var impTaskBox = E('div', { 'class': 'tm-result-slot' });
		var refreshBundlesFn = null;

		var tabBackupPane = E('div', { 'class': 'tm-tab-pane', 'data-tab': 'backup' }, [
			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, t('backup.manual.title')),
				E('p', { style: 'font-size:13px;color:#555;' }, t('backup.manual.desc')),
				E('div', { 'class': 'tm-actions' }, [
					E('button', {
						'class': 'btn cbi-button cbi-button-apply',
						click: ui.createHandlerFn(this, function() {
							return callRunBackup().then(function(res) {
								res = res || {};
								if (!res.ok || !res.task_id) {
									backupTaskBox.innerHTML = '';
									backupTaskBox.appendChild(E('div', { 'class': 'alert-message warning' }, t('backup.manual.start_failed', { err: textOrUnknown(res.error) })));
									return;
								}
								startTaskPolling(res.task_id, backupTaskBox, function() {
									refreshBackupList();
								});
							});
						})
					}, t('backup.action.run'))
				]),
				backupTaskBox
			]),

			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, t('backup.schedule.title')),
				E('p', { style: 'font-size:12px;color:#555;' }, t('backup.schedule.policy_hint')),
				E('div', { 'class': 'tm-form-grid' }, [
					E('div', { 'class': 'tm-field' }, [E('label', {}, t('backup.schedule.switch_label')), cronEnabledEl]),
					E('div', { 'class': 'tm-field' }, [E('label', {}, t('backup.schedule.cycle_label')), cronWeekdayEl]),
					E('div', { 'class': 'tm-field' }, [E('label', {}, t('backup.schedule.hour_label')), cronHourEl]),
					E('div', { 'class': 'tm-field' }, [E('label', {}, t('backup.schedule.minute_label')), cronMinEl]),
					E('div', { 'class': 'tm-field' }, [E('label', {}, t('backup.schedule.keep_label')), cronKeepEl])
				]),
				E('div', { 'class': 'tm-actions' }, [
					E('button', {
						'class': 'btn cbi-button cbi-button-apply',
						click: ui.createHandlerFn(this, function() {
							return callBackupScheduleSet(
								cronEnabledEl.value,
								cronHourEl.value,
								cronMinEl.value,
								cronWeekdayEl.value,
								cronKeepEl.value
							).then(function(res) {
								res = res || {};
								if (!res.ok) {
									cronResultBox.innerHTML = '';
									cronResultBox.appendChild(E('div', { 'class': 'alert-message warning' }, t('backup.schedule.save_failed', { err: textOrUnknown(res.error) })));
									return;
								}
								res.cron_active = !!res.enabled;
								renderSchedStatus(res);
								refreshBackupList();
							});
						})
					}, t('backup.schedule.save'))
				]),
				cronResultBox
			]),

			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, [t('backup.list.title'), backupListTimeEl]),
				backupAlertBox,
				backupMetaLine,
				backupPolicyLine,
				E('div', { 'class': 'tm-actions' }, [
					E('button', {
						'class': 'btn cbi-button',
						click: ui.createHandlerFn(this, function() { return refreshBackupList(); })
					}, t('backup.list.refresh')),
					E('button', {
						'class': 'btn cbi-button',
						click: ui.createHandlerFn(this, function() {
							return callBackupPruneDryrun().then(function(res) {
								res = res || {};
								backupPruneBox.innerHTML = '';
								if (!res.ok) {
									backupPruneBox.appendChild(E('div', { 'class': 'alert-message warning' }, t('backup.prune.preview_failed', { err: textOrUnknown(res.error) })));
									return;
								}
								var list = Array.isArray(res.to_delete) ? res.to_delete : [];
								if (list.length === 0) {
									backupPruneBox.appendChild(E('div', { 'class': 'alert-message' }, t('backup.prune.preview_empty', {
										protected: res.protected_count || 0,
										keep: res.keep_count || 0
									})));
									return;
								}
								var ul = E('ul', { style: 'margin:6px 0 0 18px;font-size:12px;' });
								list.forEach(function(item) {
									ul.appendChild(E('li', {}, textOrUnknown(item.name) + ' (' + formatBytes(item.size_bytes) + ', ' + textOrUnknown(item.created_at) + ')'));
								});
								backupPruneBox.appendChild(E('div', { 'class': 'alert-message warning' }, [
									E('div', {}, t('backup.prune.preview_summary', {
										count: list.length,
										size: formatBytes(res.reclaim_bytes || 0),
										protected: res.protected_count || 0,
										keep: res.keep_count || 0
									})),
									ul
								]));
							});
						})
					}, t('backup.prune.preview_btn'))
				]),
				backupPruneBox,
				E('div', { 'class': 'tm-table-wrap' }, [
					E('table', { 'class': 'table' }, [
						E('thead', {}, E('tr', { 'class': 'tr table-titles' }, [
							E('th', { 'class': 'th' }, t('backup.list.col_file')),
							E('th', { 'class': 'th' }, t('backup.list.col_time')),
							E('th', { 'class': 'th' }, t('backup.list.col_size')),
							E('th', { 'class': 'th' }, t('backup.list.col_integrity')),
							E('th', { 'class': 'th' }, t('backup.list.col_action'))
						])),
						backupListBody
					])
				]),
				E('p', { style: 'font-size:12px;color:#666;margin-top:8px;' }, t('backup.restore.ssh_hint'))
			]),

			(function() {
				var expPassEl = E('input', { type: 'password', autocomplete: 'new-password', placeholder: t('ui.bundle.exp_pass_placeholder') });
				var expConfEl = E('input', { type: 'password', autocomplete: 'new-password', placeholder: t('ui.bundle.exp_conf_placeholder') });
				var expReqGfDbEl = E('input', { type: 'checkbox' });

				var bundleFileSelect = E('select', { 'class': 'cbi-input-select' });
				var bundleListBody = E('tbody', {});
				var bundleListTimeEl = E('span', {});

				var upFileEl = E('input', { type: 'file', accept: '.enc' });
				var upResultBox = E('div', { 'class': 'tm-result-slot' });

				var impPassEl = E('input', { type: 'password', autocomplete: 'off', placeholder: t('ui.bundle.imp_pass_placeholder') });
				var impInspectBox = E('div', { 'class': 'tm-result-slot' });

				function renderBundleList(res) {
					res = res || {};
					bundleListTimeEl.innerHTML = '';
					bundleListTimeEl.appendChild(makeTimestampBadge(res.checked_at));
					var list = Array.isArray(res.bundles) ? res.bundles : [];
					bundleListBody.innerHTML = '';
					bundleFileSelect.innerHTML = '';
					if (list.length === 0) {
						bundleListBody.appendChild(E('tr', { 'class': 'tr' }, [
							E('td', { 'class': 'td', colspan: '5' }, t('ui.bundle.empty'))
						]));
						bundleFileSelect.appendChild(E('option', { value: '' }, t('ui.bundle.select_empty')));
						return;
					}
					list.forEach(function(b) {
						bundleFileSelect.appendChild(E('option', { value: b.file }, b.file + ' (' + (b.source === 'uploaded' ? t('ui.bundle.src_uploaded') : t('ui.bundle.src_exported')) + ')'));
						var badges = [E('span', {}, textOrUnknown(b.file))];
						if (b.is_old) {
							badges.push(E('span', { 'class': 'tm-badge-old' }, t('ui.bundle.old_badge')));
						}
						var dlCell = b.source === 'exported'
							? E('a', {
								'class': 'btn cbi-button cbi-button-action',
								href: '/cgi-bin/teslamate-transfer?action=download_bundle&file=' + encodeURIComponent(b.file)
							}, t('ui.bundle.download_btn'))
							: E('span', { style: 'font-size:12px;color:#666;' }, t('ui.bundle.uploaded_wait'));
						bundleListBody.appendChild(E('tr', { 'class': 'tr' }, [
							E('td', { 'class': 'td' }, badges),
							E('td', { 'class': 'td' }, b.source === 'uploaded' ? t('ui.bundle.src_browser') : t('ui.bundle.src_local')),
							E('td', { 'class': 'td' }, textOrUnknown(b.mtime)),
							E('td', { 'class': 'td' }, formatBytes(b.size_bytes) + ' / SHA256:' + textOrUnknown(b.sha256_status)),
							E('td', { 'class': 'td' }, [dlCell])
						]));
					});
				}
				bundleListBody.appendChild(E('tr', { 'class': 'tr' }, [
					E('td', { 'class': 'td', colspan: '5' }, t('ui.tab.loading'))
				]));

				function refreshBundles() {
					return callBundleList().then(function(res) { renderBundleList(res || {}); });
				}
				refreshBundlesFn = refreshBundles;

				function openImportConfirmModal(targetFile, passVal) {
					var chkEl = E('input', { type: 'checkbox' });
					var nameInput = E('input', { type: 'text', style: 'width:100%;margin-top:6px;', placeholder: t('ui.bundle.modal_input_placeholder', { file: targetFile }) });
					var errLine = E('p', { style: 'color:#c62828;font-size:12px;margin-top:6px;' });
					ui.showModal(t('ui.bundle.modal_title'), [
						E('div', { 'class': 'alert-message warning' }, [
							E('p', { style: 'font-weight:bold;' }, t('ui.bundle.modal_warn_title')),
							E('p', {}, t('ui.bundle.modal_warn_desc'))
						]),
						E('p', { style: 'margin:8px 0;' }, t('ui.bundle.modal_target', { file: targetFile })),
						E('label', { style: 'display:flex;gap:8px;align-items:center;margin:8px 0;' }, [
							chkEl,
							E('span', {}, t('ui.bundle.modal_ack'))
						]),
						E('p', { style: 'font-size:13px;' }, t('ui.bundle.modal_input_label')),
						nameInput,
						errLine,
						E('div', { 'class': 'right', style: 'margin-top:12px;display:flex;gap:8px;justify-content:flex-end;flex-wrap:wrap;' }, [
							E('button', { 'class': 'btn', click: ui.hideModal }, t('ui.common.cancel')),
							E('button', {
								'class': 'btn cbi-button cbi-button-negative',
								click: function() {
									if (!chkEl.checked) {
										errLine.textContent = t('ui.bundle.modal_err_unchecked');
										return;
									}
									if (nameInput.value.trim() !== targetFile) {
										errLine.textContent = t('ui.bundle.modal_err_mismatch');
										return;
									}
									ui.hideModal();
									callBundleImport(targetFile, passVal, 'YES', targetFile).then(function(res) {
										res = res || {};
										if (!res.ok || !res.task_id) {
											impTaskBox.innerHTML = '';
											impTaskBox.appendChild(E('div', { 'class': 'alert-message warning' }, t('ui.bundle.import_start_failed', { err: textOrUnknown(res.error) })));
											return;
										}
										startTaskPolling(res.task_id, impTaskBox, function(ok, finalRes) {
											if (ok && finalRes && finalRes.result && finalRes.result.reconcile_after) {
												var rec = finalRes.result.reconcile_after;
												impTaskBox.appendChild(E('div', { 'class': 'alert-message notice', style: 'margin-top:8px;' }, [
													E('p', { style: 'font-weight:bold;' }, t('ui.bundle.reconcile_title', { health: textOrUnknown(finalRes.result.health_check) })),
													E('p', {}, t('ui.bundle.reconcile_drives', { count: textOrUnknown(rec.drives_count), latest: textOrUnknown(rec.drives_latest) })),
													E('p', {}, t('ui.bundle.reconcile_charges', { count: textOrUnknown(rec.charges_count), latest: textOrUnknown(rec.charges_latest) })),
													E('p', {}, t('ui.bundle.reconcile_geo', { geo: textOrUnknown(rec.geofences_count), pos: textOrUnknown(rec.positions_count) }))
												]));
											}
										});
									});
								}
							}, t('ui.bundle.modal_confirm_btn'))
						])
					]);
				}

				return E('div', { 'class': 'cbi-section' }, [
					E('h3', {}, [t('ui.bundle.section_title'), bundleListTimeEl]),
					E('p', { style: 'font-size:13px;color:#555;' }, t('ui.bundle.desc')),
					E('div', { 'class': 'tm-guide-card' }, [
						E('h4', { style: 'margin-top:0;' }, t('ui.bundle.step1_title')),
						E('div', { 'class': 'tm-form-grid' }, [
							E('div', { 'class': 'tm-field' }, [E('label', {}, t('ui.bundle.exp_pass_label')), expPassEl]),
							E('div', { 'class': 'tm-field' }, [E('label', {}, t('ui.bundle.exp_conf_label')), expConfEl])
						]),
						E('label', { style: 'display:flex;gap:8px;align-items:center;font-size:13px;margin:6px 0;' }, [
							expReqGfDbEl,
							E('span', {}, t('ui.bundle.req_gfdb_label'))
						]),
						E('div', { 'class': 'tm-actions' }, [
							E('button', {
								'class': 'btn cbi-button cbi-button-apply',
								click: ui.createHandlerFn(this, function() {
									var p1 = expPassEl.value;
									var p2 = expConfEl.value;
									var reqGf = expReqGfDbEl.checked ? '1' : '0';
									expPassEl.value = '';
									expConfEl.value = '';
									if (p1.length < 8) {
										bundleExpTaskBox.innerHTML = '';
										bundleExpTaskBox.appendChild(E('div', { 'class': 'alert-message warning' }, t('ui.bundle.err_pass_short')));
										return;
									}
									if (p1 !== p2) {
										bundleExpTaskBox.innerHTML = '';
										bundleExpTaskBox.appendChild(E('div', { 'class': 'alert-message warning' }, t('ui.bundle.err_pass_mismatch')));
										return;
									}
									return callBundleExport(p1, p2, reqGf).then(function(res) {
										res = res || {};
										if (!res.ok || !res.task_id) {
											bundleExpTaskBox.innerHTML = '';
											bundleExpTaskBox.appendChild(E('div', { 'class': 'alert-message warning' }, t('ui.bundle.export_start_failed', { err: textOrUnknown(res.error) })));
											return;
										}
										startTaskPolling(res.task_id, bundleExpTaskBox, function(ok) {
											if (ok) refreshBundles();
										});
									});
								})
							}, t('ui.bundle.export_btn')),
							E('button', {
								'class': 'btn cbi-button',
								click: ui.createHandlerFn(this, function() { return refreshBundles(); })
							}, t('ui.bundle.refresh_btn'))
						]),
						bundleExpTaskBox,
						E('div', { 'class': 'tm-table-wrap' }, [
							E('table', { 'class': 'table' }, [
								E('thead', {}, E('tr', { 'class': 'tr table-titles' }, [
									E('th', { 'class': 'th' }, t('ui.bundle.col_file')),
									E('th', { 'class': 'th' }, t('ui.bundle.col_source')),
									E('th', { 'class': 'th' }, t('ui.bundle.col_time')),
									E('th', { 'class': 'th' }, t('ui.bundle.col_size')),
									E('th', { 'class': 'th' }, t('ui.bundle.col_download'))
								])),
								bundleListBody
							])
						])
					]),

					E('div', { 'class': 'tm-guide-card' }, [
						E('h4', { style: 'margin-top:0;' }, t('ui.bundle.step2_title')),
						E('div', { 'class': 'tm-actions' }, [
							upFileEl,
							E('button', {
								'class': 'btn cbi-button',
								click: ui.createHandlerFn(this, function() {
									var f = upFileEl.files && upFileEl.files[0];
									upResultBox.innerHTML = '';
									if (!f) {
										upResultBox.appendChild(E('div', { 'class': 'alert-message warning' }, t('ui.bundle.err_no_file')));
										return;
									}
									if (f.size > 268435456) {
										upResultBox.appendChild(E('div', { 'class': 'alert-message warning' }, t('ui.bundle.err_too_large')));
										return;
									}
									upResultBox.appendChild(E('div', { 'class': 'alert-message notice' }, t('ui.bundle.uploading')));
									var upUrl = '/cgi-bin/teslamate-transfer?action=upload_bundle&file=' + encodeURIComponent(f.name);
									return fetch(upUrl, {
										method: 'POST',
										credentials: 'same-origin',
										headers: { 'Content-Type': 'application/octet-stream' },
										body: f
									}).then(function(r) { return r.json(); }).then(function(res) {
										upResultBox.innerHTML = '';
										if (res && res.ok) {
											upResultBox.appendChild(E('div', { 'class': 'alert-message notice' }, t('ui.bundle.upload_saved', { msg: textOrUnknown(res.message), file: textOrUnknown(res.file) })));
											refreshBundles();
										} else {
											upResultBox.appendChild(E('div', { 'class': 'alert-message warning' }, t('ui.bundle.upload_rejected', { err: textOrUnknown(res && res.error) })));
										}
									}).catch(function(err) {
										upResultBox.innerHTML = '';
										upResultBox.appendChild(E('div', { 'class': 'alert-message warning' }, t('ui.bundle.upload_failed', { err: String(err) })));
									});
								})
							}, t('ui.bundle.upload_btn'))
						]),
						upResultBox,
						E('div', { 'class': 'tm-form-grid' }, [
							E('div', { 'class': 'tm-field' }, [E('label', {}, t('ui.bundle.select_label')), bundleFileSelect]),
							E('div', { 'class': 'tm-field' }, [E('label', {}, t('ui.bundle.imp_pass_label')), impPassEl])
						]),
						E('div', { 'class': 'tm-actions' }, [
							E('button', {
								'class': 'btn cbi-button',
								click: ui.createHandlerFn(this, function() {
									var targetFile = bundleFileSelect.value;
									var pw = impPassEl.value;
									if (!targetFile || !pw) {
										impInspectBox.innerHTML = '';
										impInspectBox.appendChild(E('div', { 'class': 'alert-message warning' }, t('ui.bundle.err_need_file_pw')));
										return;
									}
									return callBundleInspect(targetFile, pw).then(function(res) {
										res = res || {};
										impInspectBox.innerHTML = '';
										if (!res.ok) {
											impInspectBox.appendChild(E('div', { 'class': 'alert-message warning' }, t('ui.bundle.inspect_failed', { err: textOrUnknown(res.error) })));
											return;
										}
										var m = res.manifest || {};
										var rec = m.reconcile_baseline || {};
										impInspectBox.appendChild(E('div', { 'class': 'alert-message notice' }, [
											E('p', { style: 'font-weight:bold;' }, t('ui.bundle.inspect_ok')),
											E('p', {}, t('ui.bundle.inspect_meta', { time: textOrUnknown(m.created_at), pg: textOrUnknown(m.pg_version), gfdb: textOrUnknown(m.grafana_db_status) })),
											E('p', {}, t('ui.bundle.inspect_reconcile', { drives: textOrUnknown(rec.drives_count), latest: textOrUnknown(rec.drives_latest), charges: textOrUnknown(rec.charges_count), geo: textOrUnknown(rec.geofences_count) })),
											E('p', { style: 'font-size:12px;' }, t('ui.bundle.inspect_keys', { keys: Array.isArray(m.env_whitelist_keys) ? m.env_whitelist_keys.join(', ') : t('ui.common.unknown') }))
										]));
									});
								})
							}, t('ui.bundle.inspect_btn'))
						]),
						E('div', { 'class': 'tm-danger-row' }, [
							E('button', {
								'class': 'btn cbi-button cbi-button-negative',
								click: ui.createHandlerFn(this, function() {
									var targetFile = bundleFileSelect.value;
									var pw = impPassEl.value;
									impPassEl.value = '';
									if (!targetFile || pw.length < 8) {
										impTaskBox.innerHTML = '';
										impTaskBox.appendChild(E('div', { 'class': 'alert-message warning' }, t('ui.bundle.err_import_pw')));
										return;
									}
									openImportConfirmModal(targetFile, pw);
								})
							}, t('ui.bundle.import_btn'))
						]),
						impInspectBox,
						impTaskBox
					])
				]);
			})()
		]);

		// ================================================================
		// Tab 3: 升级与回滚（检查更新 + 一键升级 + 双回滚 + 演练）
		// ================================================================
		var updateResultBox = E('div', { 'class': 'tm-result-slot', style: 'color:#555;' }, t('ui.upgrade.check_hint'));
		var selfUpdateBox = E('div', { 'class': 'tm-result-slot', style: 'color:#555;' }, t('ui.selfupdate.hint'));
		var updateTimeEl = E('span', {});
		var upgradeVersionInput = E('input', { type: 'text', placeholder: t('ui.upgrade.ver_placeholder', { version: 'x.y.z' }) });
		var upgradeVersionLabel = E('label', {}, t('ui.upgrade.target_version', { version: 'x.y.z' }));
		// 目标版本号示例随版本动：检查到官方最新版后示例换成最新版，
		// 没检查时用 x.y.z 通用写法，不写死旧版本号误导用户
		function updateUpgradeVersionExample(ver) {
			var v = String(ver || '').trim().replace(/^v/, '');
			if (!/^[0-9]+(\.[0-9]+){1,3}(-[A-Za-z0-9.-]+)?$/.test(v)) return;
			upgradeVersionLabel.textContent = t('ui.upgrade.target_version', { version: v });
			upgradeVersionInput.placeholder = t('ui.upgrade.ver_placeholder', { version: v });
		}
		var upgradeComposeInput = E('input', { type: 'text', placeholder: t('ui.upgrade.compose_placeholder') });
		var upgradeTaskBox = E('div', { 'class': 'tm-result-slot' });
		var rollbackResultBox = E('div', { 'class': 'tm-result-slot' });

		function openUpgradeConfirmModal() {
			var tver = upgradeVersionInput.value.trim();
			var cdir = upgradeComposeInput.value.trim();
			var ack1 = E('input', { type: 'checkbox', style: 'margin-right:6px;' });
			var ack2 = E('input', { type: 'checkbox', style: 'margin-right:6px;' });
			var confirmInput = E('input', { type: 'text', style: 'width:100%;margin-top:6px;', placeholder: t('ui.upgrade.modal_input_placeholder') });
			var errEl = E('p', { style: 'color:#c62828;font-size:12px;margin-top:6px;' }, '');

			ui.showModal(t('ui.upgrade.modal_title'), [
				E('div', { 'class': 'alert-message warning' }, t('ui.upgrade.modal_warn')),
				E('p', {}, t('ui.upgrade.modal_target', { ver: tver || t('ui.upgrade.modal_auto_latest'), dir: cdir || t('ui.upgrade.modal_auto_detect') })),
				E('p', { style: 'font-size:13px;color:#555;' }, t('ui.upgrade.modal_flow')),
				E('label', { style: 'display:block;margin-top:8px;cursor:pointer;' }, [ack1, t('ui.upgrade.modal_ack1')]),
				E('label', { style: 'display:block;margin-top:6px;cursor:pointer;' }, [ack2, t('ui.upgrade.modal_ack2')]),
				E('div', { style: 'margin-top:8px;' }, [E('label', {}, t('ui.upgrade.modal_input_label')), confirmInput]),
				errEl,
				E('div', { 'class': 'right', style: 'margin-top:12px;display:flex;gap:8px;justify-content:flex-end;flex-wrap:wrap;' }, [
					E('button', { 'class': 'btn', click: ui.hideModal }, t('ui.common.cancel')),
					E('button', {
						'class': 'btn cbi-button-apply',
						click: ui.createHandlerFn(this, function() {
							if (!ack1.checked || !ack2.checked) {
								errEl.textContent = t('ui.upgrade.modal_err_unchecked');
								return;
							}
							if (confirmInput.value.trim() !== 'YES') {
								errEl.textContent = t('ui.upgrade.modal_err_mismatch');
								return;
							}
							return callRunUpgrade(tver, cdir, 'YES').then(function(res) {
								res = res || {};
								if (!res.ok || !res.task_id) {
									errEl.textContent = t('ui.upgrade.modal_start_failed', { err: textOrUnknown(res.error) });
									return;
								}
								ui.hideModal();
								startTaskPolling(res.task_id, upgradeTaskBox, function() {
									refreshBackupList();
								});
							});
						})
					}, t('ui.upgrade.modal_confirm_btn'))
				])
			]);
		}

		function openRollbackConfirmModal(dryInfo) {
			var bname = (dryInfo && dryInfo.backup_file) ? dryInfo.backup_file.split('/').pop() : '';
			var ack = E('input', { type: 'checkbox', style: 'margin-right:6px;' });
			var bInput = E('input', { type: 'text', style: 'width:100%;margin-top:6px;', placeholder: t('ui.rollback.modal_input_placeholder', { file: bname }) });
			var errEl = E('p', { style: 'color:#c62828;font-size:12px;margin-top:6px;' }, '');

			ui.showModal(t('ui.rollback.modal_title'), [
				E('div', { 'class': 'alert-message warning' }, t('ui.rollback.modal_warn')),
				E('p', {}, t('ui.rollback.modal_images', { tm: textOrUnknown(dryInfo.old_tm_tag), gf: textOrUnknown(dryInfo.old_gf_tag) })),
				E('p', {}, t('ui.rollback.modal_snapshot', { file: textOrUnknown(bname), sha: textOrUnknown(dryInfo.sha256_check) })),
				E('label', { style: 'display:block;margin-top:8px;cursor:pointer;' }, [ack, t('ui.rollback.modal_ack')]),
				E('div', { style: 'margin-top:8px;' }, [E('label', {}, t('ui.rollback.modal_input_label')), bInput]),
				errEl,
				E('div', { 'class': 'right', style: 'margin-top:12px;display:flex;gap:8px;justify-content:flex-end;flex-wrap:wrap;' }, [
					E('button', { 'class': 'btn', click: ui.hideModal }, t('ui.common.cancel')),
					E('button', {
						'class': 'btn cbi-button-negative',
						click: ui.createHandlerFn(this, function() {
							if (!ack.checked) { errEl.textContent = t('ui.rollback.modal_err_unchecked'); return; }
							if (bInput.value.trim() !== bname) { errEl.textContent = t('ui.rollback.modal_err_mismatch'); return; }
							return callRunRollback('YES', bInput.value.trim()).then(function(res) {
								res = res || {};
								if (!res.ok || !res.task_id) {
									errEl.textContent = t('ui.rollback.modal_start_failed', { err: textOrUnknown(res.error) });
									return;
								}
								ui.hideModal();
								startTaskPolling(res.task_id, rollbackResultBox);
							});
						})
					}, t('ui.rollback.modal_confirm_btn'))
				])
			]);
		}


		// 检查类按钮共用：失败人话提示（不把原始异常直接甩给用户）
		function checkFailText(err) {
			var detail = String((err && err.message) || err || '');
			return (I18N_LANG === 'en')
				? ('Check failed: cannot reach the backend or the network is too slow (GitHub via proxy may time out). Please wait a moment and try again.' + (detail ? (' Detail: ' + detail) : ''))
				: ('检查失败：暂时联系不上后台，或网络太慢（经代理访问 GitHub 可能超时）。请稍等片刻再点一次。' + (detail ? ('详情：' + detail) : ''));
		}

		// 自更新成功后自动刷新：新版 view 文件名带构建号，刷新即新版不用强制刷新
		function showSelfUpdateRefreshHint() {
			selfUpdateBox.appendChild(E('div', { 'class': 'alert-message notice', style: 'margin-top:8px;' }, [
				E('p', { style: 'font-weight:bold;' }, t('ui.selfupdate.auto_refresh')),
				E('button', {
					'class': 'btn cbi-button cbi-button-apply',
					click: function() { window.location.reload(); }
				}, (I18N_LANG === 'en') ? 'Refresh page now' : '立即刷新页面')
			]));
			window.setTimeout(function() { window.location.reload(); }, 3000);
		}

		function renderSelfUpdateCheckResult(res) {
			res = res || {};
			selfUpdateBox.innerHTML = '';
			if (!res.ok) {
				selfUpdateBox.appendChild(E('div', { 'class': 'alert-message warning' }, textOrUnknown(res.error || res.raw_message)));
				return;
			}
			var children = [E('p', {}, localizeBackendText(res.message))];
			if (res.update_available) {
				if (res.release_notes) children.push(E('pre', { style: 'white-space:pre-wrap;font-size:12px;' }, String(res.release_notes).slice(0, 2000)));
				var applyBtn = E('button', {
					'class': 'btn cbi-button cbi-button-apply',
					click: function() {
						if (applyBtn.disabled) return;
						if (!window.confirm(t('ui.selfupdate.confirm'))) return;
						applyBtn.disabled = true;
						callRunSelfUpdate('YES').then(function(r2) {
							r2 = r2 || {};
							if (r2.task_id) {
								startTaskPolling(r2.task_id, selfUpdateBox, function(ok) {
									if (ok) showSelfUpdateRefreshHint();
								});
							} else {
								applyBtn.disabled = false;
								selfUpdateBox.appendChild(E('div', { 'class': 'alert-message warning' }, textOrUnknown(r2.error)));
							}
						}).catch(function(err) {
							applyBtn.disabled = false;
							selfUpdateBox.appendChild(E('div', { 'class': 'alert-message warning' }, checkFailText(err)));
						});
					}
				}, t('ui.selfupdate.apply'));
				children.push(applyBtn);
			}
			selfUpdateBox.appendChild(E('div', { 'class': 'alert-message notice' }, children));
		}

		function renderCheckUpdateResult(res) {
			res = res || {};
			updateTimeEl.innerHTML = '';
			updateTimeEl.appendChild(makeTimestampBadge(res.checked_at));
			updateResultBox.innerHTML = '';
			if (res.ok === false) {
				updateResultBox.appendChild(E('div', { 'class': 'alert-message warning' }, textOrUnknown(res.error || res.raw_message)));
				return;
			}
			updateResultBox.appendChild(E('div', { 'class': 'alert-message notice' }, [
				E('p', {}, t('update.label.current') + ': ' + textOrUnknown(res.current_version) + ' | ' + t('update.label.latest') + ': ' + textOrUnknown(res.latest_version)),
				E('p', {}, localizeBackendText(res.update_message)),
				E('p', {}, 'PostgreSQL: ' + textOrUnknown(res.postgres_image) + (res.postgres_warning ? (' — ' + res.postgres_warning) : '')),
				E('p', {}, t('update.label.disk') + ': ' + localizeBackendText(res.disk_notice))
			]));
			if (res.latest_version && res.latest_version !== '未知') {
				upgradeVersionInput.value = String(res.latest_version).replace(/^v/, '');
				updateUpgradeVersionExample(res.latest_version);
			} else if (res.current_version) {
				updateUpgradeVersionExample(res.current_version);
			}
		}

		// 两个检查都走后台任务异步查（同步查 GitHub 60~120 秒必撞 ubus 超时），
		// 防连点用 dataset.busy：createHandlerFn 会先禁用按钮再调用处理函数，
		// 若用 if (btn.disabled) return 守卫会永远命中、点击毫无反应
		var selfCheckBtn = E('button', {
			'class': 'btn cbi-button',
			click: ui.createHandlerFn(this, function() {
				if (selfCheckBtn.dataset.busy === '1') return;
				selfCheckBtn.dataset.busy = '1';
				selfUpdateBox.innerHTML = '';
				selfUpdateBox.appendChild(E('div', { 'class': 'alert-message notice' }, t('ui.common.checking')));
				return callSelfUpdateCheck().then(function(res) {
					res = res || {};
					if (!res.task_id) {
						delete selfCheckBtn.dataset.busy;
						selfUpdateBox.innerHTML = '';
						selfUpdateBox.appendChild(E('div', { 'class': 'alert-message warning' }, t('ui.common.bad_response') + textOrUnknown(res.error)));
						return;
					}
					startTaskPolling(res.task_id, selfUpdateBox, function(ok, finalRes) {
						delete selfCheckBtn.dataset.busy;
						if (finalRes && finalRes.result) renderSelfUpdateCheckResult(finalRes.result);
					});
				}).catch(function(err) {
					delete selfCheckBtn.dataset.busy;
					selfUpdateBox.innerHTML = '';
					selfUpdateBox.appendChild(E('div', { 'class': 'alert-message warning' }, checkFailText(err)));
				});
			})
		}, t('ui.selfupdate.check'));

		var checkUpdateBtn = E('button', {
			'class': 'btn cbi-button',
			click: ui.createHandlerFn(this, function() {
				if (checkUpdateBtn.dataset.busy === '1') return;
				checkUpdateBtn.dataset.busy = '1';
				updateResultBox.innerHTML = '';
				updateResultBox.appendChild(E('div', { 'class': 'alert-message notice' }, t('ui.common.checking')));
				return callCheckUpdate().then(function(res) {
					res = res || {};
					if (!res.task_id) {
						delete checkUpdateBtn.dataset.busy;
						updateResultBox.innerHTML = '';
						updateResultBox.appendChild(E('div', { 'class': 'alert-message warning' }, t('ui.common.bad_response') + textOrUnknown(res.error)));
						return;
					}
					startTaskPolling(res.task_id, updateResultBox, function(ok, finalRes) {
						delete checkUpdateBtn.dataset.busy;
						if (finalRes && finalRes.result) renderCheckUpdateResult(finalRes.result);
					});
				}).catch(function(err) {
					delete checkUpdateBtn.dataset.busy;
					updateResultBox.innerHTML = '';
					updateResultBox.appendChild(E('div', { 'class': 'alert-message warning' }, checkFailText(err)));
				});
			})
		}, t('update.action.check'));

		var tabUpgradePane = E('div', { 'class': 'tm-tab-pane', 'data-tab': 'upgrade' }, [
			E('div', { 'class': 'alert-message warning', style: 'margin-bottom:12px;' }, [
				E('p', { style: 'font-weight:bold;' }, t('upgrade.notice.untested')),
				E('p', {}, t('ui.upgrade.untested_tip'))
			]),

			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, t('ui.selfupdate.title')),
				E('p', { style: 'font-size:13px;color:#555;' }, t('ui.selfupdate.desc')),
				E('div', { 'class': 'tm-actions' }, [selfCheckBtn]),
				selfUpdateBox
			]),

			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, [t('ui.upgrade.step1_title'), updateTimeEl]),
				E('div', { 'class': 'tm-actions' }, [checkUpdateBtn]),
				updateResultBox
			]),

			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, t('ui.upgrade.step2_title')),
				E('p', { style: 'font-size:13px;color:#555;' }, t('ui.upgrade.step2_desc')),
				E('div', { 'class': 'tm-form-grid' }, [
					E('div', { 'class': 'tm-field' }, [upgradeVersionLabel, upgradeVersionInput]),
					E('div', { 'class': 'tm-field' }, [E('label', {}, t('ui.upgrade.compose_dir')), upgradeComposeInput])
				]),
				E('div', { 'class': 'tm-actions' }, [
					E('button', {
						'class': 'btn cbi-button cbi-button-apply',
						click: function() { openUpgradeConfirmModal(); }
					}, t('upgrade.action.start'))
				]),
				upgradeTaskBox
			]),

			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, t('ui.upgrade.step3_title')),
				E('p', { style: 'font-size:13px;color:#555;' }, t('ui.upgrade.step3_desc')),
				E('div', { 'class': 'tm-actions' }, [
					E('button', {
						'class': 'btn cbi-button',
						click: ui.createHandlerFn(this, function() {
							return callRollbackDryrun().then(function(res) {
								res = res || {};
								rollbackResultBox.innerHTML = '';
								if (!res.ok) {
									rollbackResultBox.appendChild(E('div', { 'class': 'alert-message warning' }, t('ui.upgrade.dryrun_failed', { err: textOrUnknown(res.error) })));
									return;
								}
								rollbackResultBox.appendChild(E('div', { 'class': 'alert-message notice' }, [
									E('p', { style: 'font-weight:bold;' }, textOrUnknown(res.message)),
									E('p', {}, 'teslamate=' + textOrUnknown(res.old_tm_tag) + ', grafana=' + textOrUnknown(res.old_gf_tag)),
									E('p', {}, textOrUnknown(res.backup_file) + ' (' + textOrUnknown(res.sha256_check) + ')'),
									E('div', { 'class': 'tm-danger-row' }, [
										E('button', {
											'class': 'btn cbi-button cbi-button-negative',
											click: function() { openRollbackConfirmModal(res); }
										}, t('rollback.action.execute'))
									])
								]));
							});
						})
					}, t('rollback.action.dryrun'))
				]),
				rollbackResultBox
			])

		]);

		// ================================================================
		// Tab 4: 设置与仪表盘（改端口 + 修改 Grafana 密码 + 汉化 + 仪表盘包）
		// ================================================================
		// 4.0 修改服务端口（4000 / 3000）
		var portTmInput = E('input', { type: 'number', min: '1024', max: '65535', value: String(tmPort || '4000') });
		var portGfInput = E('input', { type: 'number', min: '1024', max: '65535', value: String(gfPort || '3000') });
		var portComposeInput = E('input', { type: 'text', value: '', placeholder: t('ui.port.compose_placeholder') });
		var portResultBox = E('div', { 'class': 'tm-result-slot' });

		function renderPortData(pd) {
			pd = pd || {};
			if (pd.teslamate_port) portTmInput.value = String(pd.teslamate_port);
			if (pd.grafana_port) portGfInput.value = String(pd.grafana_port);
			if (pd.compose_dir !== undefined && pd.compose_dir !== null) portComposeInput.value = String(pd.compose_dir);
			if (pd.lan_ip || pd.teslamate_port || pd.grafana_port) {
				updateEntryLinks(pd.lan_ip || lanHost, pd.teslamate_port || tmPort, pd.grafana_port || gfPort);
			}
		}

		// 4.1 改 Grafana 密码
		var gfModeEl = E('select', { 'class': 'cbi-input-select' }, [
			E('option', { value: 'api' }, t('ui.grafana.mode_api')),
			E('option', { value: 'cli' }, t('ui.grafana.mode_cli'))
		]);
		var gfUserEl = E('input', { type: 'text', value: 'admin' });
		var gfOldPwEl = E('input', { type: 'password', autocomplete: 'current-password', placeholder: t('ui.grafana.old_pw_placeholder') });
		var gfNewPwEl = E('input', { type: 'password', autocomplete: 'new-password', placeholder: t('ui.grafana.new_pw_placeholder') });
		var gfConfPwEl = E('input', { type: 'password', autocomplete: 'new-password', placeholder: t('ui.grafana.conf_pw_placeholder') });
		var gfPwResultBox = E('div', { 'class': 'tm-result-slot' });

		// 4.2 仪表盘汉化
		var zhResultBox = E('div', { 'class': 'tm-result-slot' }, t('ui.tab.loading'));
		var zhTimeEl = E('span', {});
		function renderZh(res) {
			res = res || {};
			zhTimeEl.innerHTML = '';
			zhTimeEl.appendChild(makeTimestampBadge(res.checked_at));
			zhResultBox.innerHTML = '';
			if (!res.configured && res.error) {
				zhResultBox.appendChild(E('div', { 'class': 'alert-message warning' }, [
					E('p', {}, res.error),
					E('p', { style: 'font-size:12px;margin-top:4px;' }, t('ui.zhpack.env_hint'))
				]));
				return;
			}
			if (!res.ok && res.error) {
				zhResultBox.appendChild(E('div', { 'class': 'alert-message warning' }, res.error));
				return;
			}
			zhResultBox.appendChild(E('p', {}, t('ui.zhpack.status_summary', {
				scanned: textOrUnknown(res.dashboards_scanned),
				updated: textOrUnknown(res.dashboards_updated),
				zh: textOrUnknown(res.chinese_titles !== undefined ? res.chinese_titles : res.already_zh),
				total: textOrUnknown(res.total_titles),
				pending: textOrUnknown(res.pending_updates)
			})));
			if (res.dict_zh !== undefined || res.variable_titles !== undefined) {
				zhResultBox.appendChild(E('p', { style: 'font-size:12px;color:#555;' }, t('ui.zhpack.status_detail', {
					dict: textOrUnknown(res.dict_zh),
					outside: textOrUnknown(res.unmapped),
					variable: textOrUnknown(res.variable_titles)
				})));
			}
		}

		// 4.3 仪表盘包管理：预设/预览/多包共存/冲突跳过/卸载/核对重导
		// 署名随当前仓库动态显示：默认仓库与原署名一致，非默认只显示其 owner，
		// 许可证写「以原仓库为准」，不把默认仓库的许可证套到别人头上
		var CN_DASH_DEFAULT_REPO = 'wjsall/teslamate-chinese-dashboards';
		var cnRepoEl = E('input', { type: 'text', value: CN_DASH_DEFAULT_REPO, placeholder: t('ui.cndash.repo_placeholder') });
		var cnSourceDirEl = E('input', { type: 'text', value: '', placeholder: t('ui.cndash.local_dir_placeholder') });
		var cnDashTitleEl = E('span', {});
		var cnDashLicenseEl = E('p', {});
		var cnDashTimeEl = E('span', {});
		var cnDashStatusBox = E('div', { 'class': 'tm-result-slot' }, t('ui.tab.loading'));
		var cnDashTaskBox = E('div', { 'class': 'tm-result-slot' });
		var cnDashInstalled = null; // {repo, version}（当前选中仓库的已装记录）
		var cnDashLastStatus = null; // 最近一次 status，切仓库时按新选中包重渲染本地状态
		var cnDashLastCheck = null; // {repo, latest, has_update}
		var cnRepoTouched = false; // 用户点过预设/手改过仓库后，状态刷新不得回填覆盖其选择
		var cnAutoZhEl = E('input', { type: 'checkbox', checked: 'checked' });
		var cnOverwriteEl = E('input', { type: 'checkbox' });
		var cnPacksBox = E('div', { 'class': 'tm-result-slot' });
		var cnPresets = [
			{ repo: 'wjsall/teslamate-chinese-dashboards', label: 'ui.cndash.preset_wjsall' },
			{ repo: 'jheredianet/Teslamate-CustomGrafanaDashboards', label: 'ui.cndash.preset_jheredianet' },
			{ repo: 'teslamate-org/teslamate', label: 'ui.cndash.preset_official' }
		];
		var cnPresetBox = E('div', { style: 'display:flex;flex-wrap:wrap;gap:8px;margin:8px 0;' },
			cnPresets.map(function(preset) {
				return E('button', {
					'class': 'btn cbi-button', style: 'text-align:left;white-space:normal;text-transform:none;letter-spacing:normal;',
					click: function() {
						cnRepoTouched = true;
						cnRepoEl.value = preset.repo;
						updateCnDashAttribution();
					}
				}, [E('div', { style: 'font-weight:bold;text-transform:none;' }, preset.repo),
				    E('div', { style: 'font-size:12px;' }, t(preset.label))]);
			}));

		function cnDashRepoValue() {
			return cnRepoEl.value.trim().replace(/\/+$/, '') || CN_DASH_DEFAULT_REPO;
		}

		var cnStatusRendering = false;
		function updateCnDashAttribution() {
			var repo = cnDashRepoValue();
			var isDefault = (repo.toLowerCase() === CN_DASH_DEFAULT_REPO);
			var owner = isDefault ? 'wjsall' : (repo.split('/')[0].trim() || repo);
			var vars = { owner: owner, repo: isDefault ? CN_DASH_DEFAULT_REPO : repo };
			cnDashTitleEl.textContent = isDefault
				? t('cndash.section.title', vars)
				: t('cndash.section.title_custom', vars);
			cnDashLicenseEl.textContent = isDefault
				? t('cndash.notice.license', vars)
				: t('cndash.notice.license_custom', vars);
			if (cnDashLastStatus && !cnStatusRendering) {
				cnStatusRendering = true;
				try { renderCnDashStatus(cnDashLastStatus); } finally { cnStatusRendering = false; }
			}
		}
		cnRepoEl.addEventListener('input', function() { cnRepoTouched = true; updateCnDashAttribution(); });
		cnRepoEl.addEventListener('change', function() { cnRepoTouched = true; updateCnDashAttribution(); });
		updateCnDashAttribution();

		function renderCnDashStatus(res) {
			res = res || {};
			cnDashLastStatus = res;
			var st = res.state || {};
			var packs = res.packages || [];
			// 只在用户还没选过仓库时用后端记录回填；选过预设/手改后刷新不得覆盖
			// （后端 status 固定按默认仓库查，state 可能是另一个包，回填会把选择偷换掉）
			if (!cnRepoTouched && (res.repo || st.repo)) cnRepoEl.value = String(res.repo || st.repo);
			updateCnDashAttribution();
			cnDashTimeEl.innerHTML = '';
			cnDashTimeEl.appendChild(makeTimestampBadge(res.checked_at));
			cnDashStatusBox.innerHTML = '';
			// 已装信息按当前选中仓库从多包列表取，不拿默认仓库包的状态冒充
			var selRepo = cnDashRepoValue().toLowerCase();
			var selPack = null;
			packs.forEach(function(p) {
				if (String(p.repo || '').toLowerCase() === selRepo) selPack = p;
			});
			if (!selPack && String(st.repo || '').toLowerCase() === selRepo) selPack = st;
			cnDashInstalled = (selPack && selPack.installed)
				? { repo: String(selPack.repo || ''), version: String(selPack.installed_version || '') } : null;
			if (!res.ok && res.error) {
				cnDashStatusBox.appendChild(E('div', { 'class': 'alert-message warning' }, textOrUnknown(res.error)));
				renderCnPacks(packs);
				return;
			}
			var localText = (selPack && selPack.installed)
				? t('ui.cndash.status_installed', {
					ver: textOrUnknown(selPack.installed_version),
					count: textOrUnknown(selPack.imported_count),
					time: textOrUnknown(selPack.last_imported_at)
				})
				: t('ui.cndash.status_not_installed');
			cnDashStatusBox.appendChild(E('p', { style: 'font-size:13px;color:#333;' }, t('ui.cndash.status_line', {
				local: localText,
				live: textOrUnknown(selPack && selPack.installed && selPack.live_count !== undefined ? selPack.live_count : 0)
			})));
			renderCnPacks(packs);
		}

		// 导入/卸载/核对/汉化完成后统一自动重新采集：汉化状态+已装列表+本地状态一起刷新，
		// 不用用户再手动点检查；同时失效设置页签缓存，切走再回来也不会拿旧数。
		// 刷新失败明说，不静默留旧数冒充新数。
		function refreshDashboardState() {
			if (tabCache.settings) tabCache.settings.loadedAt = 0;
			return Promise.all([
				callZhStatus().then(function(res) { renderZh(res || {}); }).catch(function(err) {
					renderZh({ ok: false, configured: true, error: t('ui.zhpack.refresh_failed', { err: textOrUnknown(err && err.message ? err.message : err) }) });
				}),
				callCnDashStatus().then(function(res) { renderCnDashStatus(res || {}); }).catch(function(err) {
					renderCnDashStatus({ ok: false, error: t('ui.cndash.refresh_failed', { err: textOrUnknown(err && err.message ? err.message : err) }), packages: (cnDashLastStatus && cnDashLastStatus.packages) || [] });
				})
			]);
		}

		function renderCnPacks(packs) {
			cnPacksBox.innerHTML = '';
			cnPacksBox.appendChild(E('p', { style: 'font-weight:bold;font-size:13px;' }, t('ui.cndash.packs_title')));
			if (!packs.length) {
				cnPacksBox.appendChild(E('p', { style: 'font-size:13px;color:#555;' }, t('ui.cndash.packs_empty')));
				return;
			}
			packs.forEach(function(pack) {
				var repo = String(pack.repo || '');
				var uninstallBtn = E('button', {
					'class': 'btn cbi-button cbi-button-negative',
					click: ui.createHandlerFn(this, function() {
						if (uninstallBtn.dataset.busy === '1') return;
						ui.showModal(t('ui.cndash.uninstall_confirm_title'), [
							E('p', {}, t('ui.cndash.uninstall_confirm_body', { repo: repo })),
							E('div', { 'class': 'right', style: 'margin-top:12px;display:flex;gap:8px;justify-content:flex-end;' }, [
								E('button', { 'class': 'btn', click: ui.hideModal }, t('ui.common.cancel')),
								E('button', {
									'class': 'btn cbi-button cbi-button-negative',
									click: function() {
										ui.hideModal();
										if (uninstallBtn.dataset.busy === '1') return;
										uninstallBtn.dataset.busy = '1';
										cnDashTaskBox.innerHTML = '';
										cnDashTaskBox.appendChild(E('div', { 'class': 'alert-message notice' }, t('ui.cndash.uninstalling', { repo: repo })));
										callCnDashUninstall(repo).then(function(res) {
											res = res || {};
											if (!res.ok || !res.task_id) {
												delete uninstallBtn.dataset.busy;
												cnDashTaskBox.innerHTML = '';
												cnDashTaskBox.appendChild(E('div', { 'class': 'alert-message warning' }, t('ui.cndash.uninstall_failed', { repo: repo, err: textOrUnknown(res.error) })));
												return;
											}
											startTaskPolling(res.task_id, cnDashTaskBox, function() {
												delete uninstallBtn.dataset.busy;
												refreshDashboardState();
											});
										}).catch(function(err) {
											delete uninstallBtn.dataset.busy;
											cnDashTaskBox.innerHTML = '';
											cnDashTaskBox.appendChild(E('div', { 'class': 'alert-message warning' }, t('ui.cndash.uninstall_failed', { repo: repo, err: textOrUnknown(err && err.message ? err.message : err) })));
										});
									}
								}, t('ui.cndash.action_uninstall'))
							])
						]);
					})
				}, t('ui.cndash.action_uninstall'));
				cnPacksBox.appendChild(E('div', { 'class': 'tm-pack-row' }, [
					E('span', { 'class': 'tm-pack-row-text' }, t('ui.cndash.pack_line', {
						repo: repo, ver: textOrUnknown(pack.installed_version),
						count: textOrUnknown(pack.live_count !== undefined ? pack.live_count : pack.imported_count),
						folder: textOrUnknown(pack.folder_title), time: textOrUnknown(pack.last_imported_at)
					})),
					uninstallBtn
				]));
			});
		}

		// 防连点用 dataset.busy：createHandlerFn 会先禁用按钮再调用处理函数，
		// 若用 if (btn.disabled) return 守卫会永远命中、点击毫无反应
		var cnDashCheckBtn = E('button', {
			'class': 'btn cbi-button',
			click: ui.createHandlerFn(this, function() {
				if (cnDashCheckBtn.dataset.busy === '1') return;
				cnDashCheckBtn.dataset.busy = '1';
				var repo = cnDashRepoValue();
				updateCnDashAttribution();
				cnDashTaskBox.innerHTML = '';
				cnDashTaskBox.appendChild(E('div', { 'class': 'alert-message notice' }, t('ui.cndash.checking_repo', { repo: repo })));
				return callCnDashCheck(repo).then(function(res) {
					delete cnDashCheckBtn.dataset.busy;
					res = res || {};
					cnDashTaskBox.innerHTML = '';
					if (!res.ok) {
						cnDashTaskBox.appendChild(E('div', { 'class': 'alert-message warning' }, t('ui.cndash.check_failed', { repo: repo, err: textOrUnknown(res.error) })));
						return;
					}
					cnDashLastCheck = { repo: repo, latest: String(res.latest_version || ''), has_update: !!res.has_update };
					cnDashTaskBox.appendChild(E('div', { 'class': 'alert-message notice' }, [
						E('p', { style: 'font-weight:bold;' }, textOrUnknown(res.message)),
						E('p', { style: 'font-size:12px;' }, t('update.label.current') + ': ' + textOrUnknown(res.current_version) + ' | ' + t('update.label.latest') + ': ' + textOrUnknown(res.latest_version) + ' | ' + textOrUnknown(res.published_at))
					]));
				}).catch(function(err) {
					delete cnDashCheckBtn.dataset.busy;
					cnDashTaskBox.innerHTML = '';
					cnDashTaskBox.appendChild(E('div', { 'class': 'alert-message warning' }, t('ui.cndash.check_failed', { repo: repo, err: textOrUnknown(err && err.message ? err.message : err) })));
				});
			})
		}, t('cndash.action.check'));

		var cnDashImportBtn = E('button', {
			'class': 'btn cbi-button cbi-button-apply',
			click: ui.createHandlerFn(this, function() {
				if (cnDashImportBtn.dataset.busy === '1') return;
				var repo = cnDashRepoValue();
				var sdir = cnSourceDirEl.value.trim();
				updateCnDashAttribution();
				// 重导会覆盖同 UID 标题与手动修改：先确认，取消不执行、不发请求
				// 确认文案必须与当前开关一致：覆盖/跳过、自动汉化开/关、本地目录来源都明说
				var confirmLines = [E('p', {}, t('ui.cndash.confirm_body', { repo: repo }))];
				confirmLines.push(E('p', { style: 'font-size:13px;' },
					t(cnOverwriteEl.checked ? 'ui.cndash.confirm_conflict_overwrite' : 'ui.cndash.confirm_conflict_skip')));
				confirmLines.push(E('p', { style: 'font-size:13px;' },
					t(cnAutoZhEl.checked ? 'ui.cndash.confirm_auto_zh_on' : 'ui.cndash.confirm_auto_zh_off')));
				if (sdir) {
					confirmLines.push(E('p', { style: 'font-size:13px;font-weight:bold;' },
						t('ui.cndash.confirm_source_dir', { dir: sdir })));
				}
				var isInstalled = !!(cnDashInstalled && cnDashInstalled.repo.toLowerCase() === repo.toLowerCase() && cnDashInstalled.version);
				var checkedThis = !sdir && cnDashLastCheck && cnDashLastCheck.repo.toLowerCase() === repo.toLowerCase();
				if (!isInstalled) {
					confirmLines.push(E('p', { style: 'font-size:13px;color:#555;' }, t('ui.cndash.confirm_not_installed')));
				} else if (checkedThis && cnDashLastCheck.has_update) {
					confirmLines.push(E('p', { style: 'font-size:13px;color:#555;' }, t('ui.cndash.confirm_has_update', { ver: cnDashInstalled.version, latest: cnDashLastCheck.latest })));
				} else if (checkedThis && !cnDashLastCheck.has_update) {
					confirmLines.push(E('p', { style: 'font-weight:bold;' }, t('ui.cndash.confirm_latest', { ver: cnDashLastCheck.latest })));
				} else {
					confirmLines.push(E('p', { style: 'font-size:13px;color:#555;' }, t('ui.cndash.confirm_installed', { ver: cnDashInstalled.version })));
				}
				confirmLines.push(E('div', { 'class': 'right', style: 'margin-top:12px;display:flex;gap:8px;justify-content:flex-end;flex-wrap:wrap;' }, [
					E('button', { 'class': 'btn', click: ui.hideModal }, t('ui.common.cancel')),
					E('button', {
						'class': 'btn cbi-button cbi-button-apply',
						click: function() {
							ui.hideModal();
							if (cnDashImportBtn.dataset.busy === '1') return;
							cnDashImportBtn.dataset.busy = '1';
							doCnDashImport(repo, sdir);
						}
					}, t('ui.cndash.confirm_btn'))
				]));
				ui.showModal(t('ui.cndash.confirm_title'), confirmLines);
			})
		}, t('cndash.action.import'));

		var cnDashPreviewBtn = E('button', {
			'class': 'btn cbi-button',
			click: ui.createHandlerFn(this, function() {
				if (cnDashPreviewBtn.dataset.busy === '1') return;
				cnDashPreviewBtn.dataset.busy = '1';
				var repo = cnDashRepoValue();
				var sdir = cnSourceDirEl.value.trim();
				cnDashTaskBox.innerHTML = '';
				cnDashTaskBox.appendChild(E('div', { 'class': 'alert-message notice' }, t('ui.cndash.previewing', { repo: repo })));
				return callCnDashPreview(repo, sdir).then(function(res) {
					res = res || {};
					if (!res.ok || !res.task_id) {
						delete cnDashPreviewBtn.dataset.busy;
						cnDashTaskBox.innerHTML = '';
						cnDashTaskBox.appendChild(E('div', { 'class': 'alert-message warning' }, t('ui.cndash.preview_failed', { repo: repo, err: textOrUnknown(res.error) })));
						return;
					}
					startTaskPolling(res.task_id, cnDashTaskBox, function(ok, finalRes) {
						delete cnDashPreviewBtn.dataset.busy;
						var result = (finalRes && finalRes.result) || {};
						if (ok && result.dashboards) {
							var lines = result.dashboards.map(function(d) {
								var mark = d.conflict ? (' [' + t('ui.cndash.preview_conflict') + ']')
									: (d.is_update ? (' [' + t('ui.cndash.preview_update') + ']') : '');
								return E('div', { style: 'font-size:12px;' }, textOrUnknown(d.title) + mark);
							});
							cnDashTaskBox.appendChild(E('div', { style: 'max-height:240px;overflow:auto;margin-top:8px;' }, lines));
						}
					});
				}).catch(function(err) {
					delete cnDashPreviewBtn.dataset.busy;
					cnDashTaskBox.innerHTML = '';
					cnDashTaskBox.appendChild(E('div', { 'class': 'alert-message warning' }, t('ui.cndash.preview_failed', { repo: repo, err: textOrUnknown(err && err.message ? err.message : err) })));
				});
			})
		}, t('ui.cndash.action_preview'));

		function doCnDashImport(repo, sdir) {
				cnDashTaskBox.innerHTML = '';
				cnDashTaskBox.appendChild(E('div', { 'class': 'alert-message notice' }, t('ui.cndash.starting_import', { repo: repo })));
				return callCnDashImport(repo, sdir, cnAutoZhEl.checked ? '1' : '0', cnOverwriteEl.checked ? '1' : '0').then(function(res) {
					res = res || {};
					if (!res.ok || !res.task_id) {
						delete cnDashImportBtn.dataset.busy;
						cnDashTaskBox.innerHTML = '';
						cnDashTaskBox.appendChild(E('div', { 'class': 'alert-message warning' }, t('ui.cndash.start_import_failed', { repo: repo, err: textOrUnknown(res.error) })));
						return;
					}
					startTaskPolling(res.task_id, cnDashTaskBox, function() {
						delete cnDashImportBtn.dataset.busy;
						refreshDashboardState();
					});
			}).catch(function(err) {
				delete cnDashImportBtn.dataset.busy;
				cnDashTaskBox.innerHTML = '';
				cnDashTaskBox.appendChild(E('div', { 'class': 'alert-message warning' }, t('ui.cndash.start_import_failed', { repo: repo, err: textOrUnknown(err && err.message ? err.message : err) })));
			});
		}

		var cnDashVerifyBtn = E('button', {
			'class': 'btn cbi-button',
			click: ui.createHandlerFn(this, function() {
				if (cnDashVerifyBtn.dataset.busy === '1') return;
				cnDashVerifyBtn.dataset.busy = '1';
				var repo = cnDashRepoValue();
				updateCnDashAttribution();
				cnDashTaskBox.innerHTML = '';
				cnDashTaskBox.appendChild(E('div', { 'class': 'alert-message notice' }, t('ui.cndash.starting_verify', { repo: repo })));
				return callCnDashVerify(repo).then(function(res) {
					res = res || {};
					if (!res.ok || !res.task_id) {
						delete cnDashVerifyBtn.dataset.busy;
						cnDashTaskBox.innerHTML = '';
						cnDashTaskBox.appendChild(E('div', { 'class': 'alert-message warning' }, t('ui.cndash.start_verify_failed', { repo: repo, err: textOrUnknown(res.error) })));
						return;
					}
					startTaskPolling(res.task_id, cnDashTaskBox, function() {
						delete cnDashVerifyBtn.dataset.busy;
						refreshDashboardState();
					});
				}).catch(function(err) {
					delete cnDashVerifyBtn.dataset.busy;
					cnDashTaskBox.innerHTML = '';
					cnDashTaskBox.appendChild(E('div', { 'class': 'alert-message warning' }, t('ui.cndash.start_verify_failed', { repo: repo, err: textOrUnknown(err && err.message ? err.message : err) })));
				});
			})
		}, t('cndash.action.verify'));

		var zhCheckBtn = E('button', {
			'class': 'btn cbi-button',
			click: ui.createHandlerFn(this, function() {
				if (zhCheckBtn.dataset.busy === '1') return;
				zhCheckBtn.dataset.busy = '1';
				zhResultBox.innerHTML = '';
				zhResultBox.appendChild(E('div', { 'class': 'alert-message notice' }, t('ui.common.checking')));
				return callZhStatus().then(function(res) {
					delete zhCheckBtn.dataset.busy;
					renderZh(res || {});
				}).catch(function(err) {
					delete zhCheckBtn.dataset.busy;
					renderZh({ ok: false, configured: true, error: t('ui.zhpack.refresh_failed', { err: textOrUnknown(err && err.message ? err.message : err) }) });
				});
			})
		}, t('zhpack.action.check'));
		var zhApplyBtn = E('button', {
			'class': 'btn cbi-button cbi-button-apply',
			click: ui.createHandlerFn(this, function() {
				if (zhApplyBtn.dataset.busy === '1') return;
				zhApplyBtn.dataset.busy = '1';
				zhResultBox.innerHTML = '';
				zhResultBox.appendChild(E('div', { 'class': 'alert-message notice' }, t('ui.common.checking')));
				return callApplyZh().then(function(res) {
					res = res || {};
					if (!res.ok || !res.task_id) {
						delete zhApplyBtn.dataset.busy;
						zhResultBox.innerHTML = '';
						zhResultBox.appendChild(E('div', { 'class': 'alert-message warning' }, t('ui.zhpack.start_failed', { err: textOrUnknown(res.error) })));
						return;
					}
					startTaskPolling(res.task_id, zhResultBox, function() {
						delete zhApplyBtn.dataset.busy;
						refreshDashboardState();
					});
				}).catch(function(err) {
					delete zhApplyBtn.dataset.busy;
					zhResultBox.innerHTML = '';
					zhResultBox.appendChild(E('div', { 'class': 'alert-message warning' }, t('ui.zhpack.start_failed', { err: textOrUnknown(err && err.message ? err.message : err) })));
				});
			})
		}, t('zhpack.action.apply'));

		var tabSettingsPane = E('div', { 'class': 'tm-tab-pane', 'data-tab': 'settings' }, [
			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, t('port.section.title')),
				E('p', { style: 'font-size:13px;color:#555;' }, t('ui.port.desc')),
				E('div', { 'class': 'tm-form-grid' }, [
					E('div', { 'class': 'tm-field' }, [E('label', {}, t('ui.port.tm_label')), portTmInput]),
					E('div', { 'class': 'tm-field' }, [E('label', {}, t('ui.port.gf_label')), portGfInput]),
					E('div', { 'class': 'tm-field' }, [E('label', {}, t('ui.port.compose_label')), portComposeInput])
				]),
				E('div', { 'class': 'tm-actions' }, [
					E('button', {
						'class': 'btn cbi-button',
						click: ui.createHandlerFn(this, function() {
							var tp = portTmInput.value.trim();
							var gp = portGfInput.value.trim();
							return callPortCheck(tp, gp).then(function(res) {
								res = res || {};
								portResultBox.innerHTML = '';
								if (res.ok) {
									portResultBox.appendChild(E('div', { 'class': 'alert-message notice' }, textOrUnknown(res.message) + ' (TeslaMate: ' + tp + ', Grafana: ' + gp + ')'));
								} else {
									portResultBox.appendChild(E('div', { 'class': 'alert-message warning' }, t('ui.port.check_failed', { err: textOrUnknown(res.error) })));
								}
							});
						})
					}, t('port.action.check'))
				]),
				E('div', { 'class': 'tm-danger-row' }, [
					E('button', {
						'class': 'btn cbi-button cbi-button-negative',
						click: ui.createHandlerFn(this, function() {
							var tp = portTmInput.value.trim();
							var gp = portGfInput.value.trim();
							var cdir = portComposeInput.value.trim();
							ui.showModal(t('ui.port.confirm_title'), [
								E('p', {}, t('ui.port.confirm_body', { tp: tp, gp: gp })),
								E('p', { style: 'font-size:13px;color:#555;margin-top:6px;' }, t('ui.port.confirm_note')),
								E('div', { 'class': 'right', style: 'margin-top:12px;display:flex;gap:8px;justify-content:flex-end;flex-wrap:wrap;' }, [
									E('button', { 'class': 'btn', click: ui.hideModal }, t('ui.common.cancel')),
									E('button', {
										'class': 'btn cbi-button cbi-button-negative',
										click: function() {
											ui.hideModal();
											callPortChange(tp, gp, cdir, 'YES').then(function(res) {
												res = res || {};
												if (!res.ok || !res.task_id) {
													portResultBox.innerHTML = '';
													portResultBox.appendChild(E('div', { 'class': 'alert-message warning' }, t('ui.port.start_failed', { err: textOrUnknown(res.error) })));
													return;
												}
												startTaskPolling(res.task_id, portResultBox, function(ok, finalRes) {
													if (ok && finalRes && finalRes.result) {
														updateEntryLinks(lanHost, finalRes.result.teslamate_port || tp, finalRes.result.grafana_port || gp);
													}
												});
											});
										}
									}, t('ui.port.confirm_btn'))
								])
							]);
						})
					}, t('port.action.apply'))
				]),
				portResultBox
			]),

			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, t('grafana.password.title')),
				E('p', { style: 'font-size:13px;color:#555;' }, t('grafana.password.notice')),
				E('div', { 'class': 'tm-form-grid' }, [
					E('div', { 'class': 'tm-field' }, [E('label', {}, t('ui.grafana.mode_label')), gfModeEl]),
					E('div', { 'class': 'tm-field' }, [E('label', {}, t('ui.grafana.user_label')), gfUserEl]),
					E('div', { 'class': 'tm-field' }, [E('label', {}, t('ui.grafana.old_pw_label')), gfOldPwEl]),
					E('div', { 'class': 'tm-field' }, [E('label', {}, t('ui.grafana.new_pw_label')), gfNewPwEl]),
					E('div', { 'class': 'tm-field' }, [E('label', {}, t('ui.grafana.conf_pw_label')), gfConfPwEl])
				]),
				E('div', { 'class': 'tm-actions' }, [
					E('button', {
						'class': 'btn cbi-button cbi-button-apply',
						click: ui.createHandlerFn(this, function() {
							var mode = gfModeEl.value;
							var user = gfUserEl.value.trim() || 'admin';
							var oldp = gfOldPwEl.value;
							var newp = gfNewPwEl.value;
							var confp = gfConfPwEl.value;
							// 立即清空密码输入框，绝不留存回显
							gfOldPwEl.value = '';
							gfNewPwEl.value = '';
							gfConfPwEl.value = '';
							return callGrafanaChangePassword(mode, user, oldp, newp, confp).then(function(res) {
								res = res || {};
								gfPwResultBox.innerHTML = '';
								if (!res.ok) {
									gfPwResultBox.appendChild(E('div', { 'class': 'alert-message warning' }, t('ui.grafana.change_failed', { err: textOrUnknown(res.error) })));
									return;
								}
								gfPwResultBox.appendChild(E('div', { 'class': 'alert-message notice' }, textOrUnknown(res.message)));
							});
						})
					}, t('grafana.password.submit'))
				]),
				gfPwResultBox
			]),

			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, [t('ui.zhpack.section_async'), zhTimeEl]),
				E('p', { style: 'font-size:13px;color:#555;' }, t('zhpack.notice.idempotent')),
				E('p', { style: 'font-size:13px;color:#555;' }, t('ui.zhpack.english_note')),
				E('div', { 'class': 'tm-actions' }, [
					zhCheckBtn,
					zhApplyBtn
				]),
				zhResultBox
			]),

			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, [cnDashTitleEl, cnDashTimeEl]),
				E('div', { 'class': 'alert-message notice', style: 'margin-bottom:10px;' }, [
					cnDashLicenseEl
				]),
				cnDashStatusBox,
				cnPacksBox,
				E('p', { style: 'font-weight:bold;font-size:13px;margin-top:10px;' }, t('ui.cndash.preset_title')),
				cnPresetBox,
				E('div', { 'class': 'tm-form-grid' }, [
					E('div', { 'class': 'tm-field' }, [E('label', {}, t('ui.cndash.repo_label')), cnRepoEl]),
					E('div', { 'class': 'tm-field' }, [E('label', {}, t('ui.cndash.local_dir_label')), cnSourceDirEl])
				]),
				E('div', { style: 'margin:8px 0;display:flex;flex-direction:column;gap:6px;' }, [
					E('label', { style: 'display:inline-flex;align-items:center;gap:6px;font-size:13px;cursor:pointer;' }, [cnAutoZhEl, t('ui.cndash.auto_zh')]),
					E('label', { style: 'display:inline-flex;align-items:center;gap:6px;font-size:13px;cursor:pointer;' }, [cnOverwriteEl, t('ui.cndash.overwrite_conflicts')])
				]),
				E('div', { 'class': 'tm-actions' }, [
					cnDashCheckBtn,
					cnDashPreviewBtn,
					cnDashImportBtn,
					cnDashVerifyBtn
				]),
				cnDashTaskBox
			]),

			// 告警与 Webhook 推送配置
			E('div', { 'class': 'cbi-section', id: 'tm-alert-webhook-section' }, [
				E('h3', {}, t('alert.webhook.section_title')),
				E('p', { style: 'font-size:13px;color:#555;' }, t('alert.webhook.desc')),
				(function() {
					return alertConfigStatusBox;
				})(),
				E('div', { style: 'margin:8px 0;' }, [
					E('label', { style: 'display:inline-flex;align-items:center;gap:6px;font-size:13px;font-weight:600;cursor:pointer;' }, [
						alertEnabledEl,
						t('alert.webhook.enable_label')
					])
				]),
				E('div', { 'class': 'tm-form-grid' }, [
					E('div', { 'class': 'tm-field' }, [
						E('label', {}, t('alert.webhook.type_label')),
						alertTypeEl
					]),
					E('div', { 'class': 'tm-field' }, [
						E('label', {}, t('alert.webhook.cooldown_label')),
						alertCooldownEl
					]),
					E('div', { 'class': 'tm-field' }, [
						E('label', {}, t('alert.webhook.disk_warn_label')),
						alertDiskWarnEl
					])
				]),
				alertFormatHintEl,
				E('div', { 'class': 'tm-form-grid' }, [
					E('div', { 'class': 'tm-field' }, [
						E('label', {}, t('alert.webhook.url_label')),
						alertUrlEl,
						E('label', { style: 'display:inline-flex;align-items:center;gap:6px;font-size:12px;font-weight:normal;margin-top:4px;cursor:pointer;' }, [
							alertClearUrlEl,
							t('alert.webhook.clear_url')
						])
					]),
					E('div', { 'class': 'tm-field' }, [
						E('label', {}, t('alert.webhook.secret_label')),
						alertSecretEl,
						E('label', { style: 'display:inline-flex;align-items:center;gap:6px;font-size:12px;font-weight:normal;margin-top:4px;cursor:pointer;' }, [
							alertClearSecretEl,
							t('alert.webhook.clear_secret')
						])
					])
				]),
				alertTgRowEl,
				E('div', { 'class': 'tm-actions' }, [
					E('button', {
						type: 'button',
						'class': 'btn cbi-button cbi-button-apply',
						click: ui.createHandlerFn(this, function() {
							var chType = alertTypeEl.value || 'generic';
							var cooldownH = Number(alertCooldownEl.value || 6);
							var diskMb = Number(alertDiskWarnEl.value || 2048);
							return callAlertConfigSet(
								!!alertEnabledEl.checked,
								chType,
								alertUrlEl.value.trim(),
								!!alertClearUrlEl.checked,
								alertSecretEl.value.trim(),
								!!alertClearSecretEl.checked,
								alertTgChatEl.value.trim(),
								isNaN(cooldownH) ? 6 : cooldownH,
								isNaN(diskMb) ? 2048 : diskMb
							).then(function(res) {
								res = res || {};
								alertActionBox.innerHTML = '';
								if (!res.ok) {
									alertActionBox.appendChild(E('div', { 'class': 'alert-message warning' }, t('alert.webhook.save_failed', { err: textOrUnknown(res.error) })));
									return;
								}
								// 保存成功后立即清空页面输入框，绝不留存敏感串
								alertUrlEl.value = '';
								alertSecretEl.value = '';
								alertClearUrlEl.checked = false;
								alertClearSecretEl.checked = false;
								renderAlertConfig(res.config || {});
								alertActionBox.appendChild(E('div', { 'class': 'alert-message notice' }, t('alert.webhook.save_ok', { msg: textOrUnknown(res.message) })));
								refreshAlertStatus();
							});
						})
					}, t('alert.webhook.save_btn')),
					E('button', {
						type: 'button',
						'class': 'btn cbi-button cbi-button-action',
						click: ui.createHandlerFn(this, function() {
							return callAlertTest().then(function(res) {
								res = res || {};
								alertActionBox.innerHTML = '';
								var n = res.notify || {};
								if (res.ok && n.ok) {
									alertActionBox.appendChild(E('div', { 'class': 'alert-message notice' }, t('alert.webhook.test_ok', { msg: textOrUnknown(n.message) })));
								} else {
									alertActionBox.appendChild(E('div', { 'class': 'alert-message warning' }, t('alert.webhook.test_failed', { err: textOrUnknown(n.message || res.error) })));
								}
								if (res.config) renderAlertConfig(res.config);
							});
						})
					}, t('alert.webhook.test_btn')),
					E('button', {
						type: 'button',
						'class': 'btn cbi-button',
						click: ui.createHandlerFn(this, function() { return refreshAlertStatus(); })
					}, t('alert.panel.refresh_btn'))
				]),
				alertActionBox
			])
		]);

		// ================================================================
		// Tab 5: 令牌获取指引（Tesla Auth CN 区 / Auth app for Tesla + 官方文档）
		// ================================================================
		var tabGuidePane = E('div', { 'class': 'tm-tab-pane', 'data-tab': 'guide' }, [
			E('div', { 'class': 'alert-message warning', style: 'margin-bottom:12px;' },
				t('ui.guide.security_notice')
			),

			E('div', { 'class': 'tm-guide-card' }, [
				E('h3', {}, t('guide.method.tesla_auth')),
				E('ol', { style: 'padding-left:20px;line-height:1.8;' }, [
					E('li', {}, [
						t('ui.guide.ta_step1_pre'),
						E('a', { href: 'https://github.com/adriankumpf/tesla_auth/releases', target: '_blank', rel: 'noopener noreferrer' }, 'Tesla Auth GitHub Releases'),
						t('ui.guide.ta_step1_post')
					]),
					E('li', {}, t('ui.guide.ta_step2')),
					E('li', {}, t('ui.guide.ta_step3')),
					E('li', {}, t('ui.guide.ta_step4')),
					E('li', {}, [
						t('ui.guide.ta_step5_pre'),
						E('a', { href: tmUrl, target: '_blank', rel: 'noopener noreferrer' }, t('ui.guide.ta_step5_link', { url: tmUrl })),
						t('ui.guide.ta_step5_post')
					])
				])
			]),

			E('div', { 'class': 'tm-guide-card' }, [
				E('h3', {}, t('guide.method.auth_app')),
				E('ol', { style: 'padding-left:20px;line-height:1.8;' }, [
					E('li', {}, t('ui.guide.app_step1')),
					E('li', {}, t('ui.guide.app_step2')),
					E('li', {}, t('ui.guide.app_step3'))
				])
			]),

			E('div', { 'class': 'tm-guide-card' }, [
				E('h3', {}, t('ui.guide.faq_title')),
				E('ul', { style: 'padding-left:20px;line-height:1.8;' }, [
					E('li', {}, [
						t('ui.guide.faq_docs_label'),
						E('a', { href: 'https://docs.teslamate.org/docs/faq', target: '_blank', rel: 'noopener noreferrer' }, 'docs.teslamate.org/docs/faq'),
						' ｜ ',
						E('a', { href: 'https://docs.teslamate.org/docs/installation/docker', target: '_blank', rel: 'noopener noreferrer' }, t('ui.guide.faq_docker_link'))
					]),
					E('li', {}, t('ui.guide.faq_fakeip')),
					E('li', {}, t('ui.guide.faq_403'))
				])
			])
		]);

		// ================================================================
		// Tab 懒加载 + 30s 轻缓存 + 移动端溢出渐隐 + 刷新恢复活跃任务进度
		// ================================================================
		var panes = [tabStatusPane, tabBackupPane, tabUpgradePane, tabSettingsPane, tabGuidePane];
		var tabDefs = [
			{ id: 'status', label: t('tabs.nav.status') },
			{ id: 'backup', label: t('tabs.nav.backup') },
			{ id: 'upgrade', label: t('tabs.nav.upgrade') },
			{ id: 'settings', label: t('tabs.nav.settings') },
			{ id: 'guide', label: t('tabs.nav.guide') }
		];
		var tabButtons = [];

		function loadTabData(tabId, forceRefresh) {
			var entry = tabCache[tabId];
			if (!entry || entry.loading) return;
			var now = Date.now();
			if (!forceRefresh && entry.loadedAt > 0 && (now - entry.loadedAt) < TAB_CACHE_TTL_MS) {
				return;
			}
			entry.loading = true;
			var done = function() {
				entry.loadedAt = Date.now();
				entry.loading = false;
			};
			if (tabId === 'status') {
				Promise.all([
					callStatus().then(function(res) { renderContainers(res || {}); }).catch(function() {}),
					callTokenStatus().then(function(res) { renderTokenStatus(res || {}); }).catch(function() {}),
					refreshDockerDisk().catch(function() {}),
					refreshAlertStatus().catch(function() {})
				]).then(done, done);
			} else if (tabId === 'backup') {
				Promise.all([
					callBackupList().then(function(res) { renderBackupList(res || {}); }).catch(function() {}),
					callBackupScheduleGet().then(function(res) { renderSchedStatus(res || {}); }).catch(function() {}),
					(refreshBundlesFn ? refreshBundlesFn().catch(function() {}) : Promise.resolve())
				]).then(done, done);
			} else if (tabId === 'settings') {
				Promise.all([
					callPortGet().then(function(res) { renderPortData(res || {}); return true; }).catch(function() { return false; }),
					callZhStatus().then(function(res) { renderZh(res || {}); return true; }).catch(function(err) {
						renderZh({ ok: false, configured: true, error: t('ui.zhpack.refresh_failed', { err: textOrUnknown(err && err.message ? err.message : err) }) });
						return false;
					}),
					callCnDashStatus().then(function(res) { renderCnDashStatus(res || {}); return true; }).catch(function(err) {
						renderCnDashStatus({ ok: false, error: t('ui.cndash.refresh_failed', { err: textOrUnknown(err && err.message ? err.message : err) }), packages: (cnDashLastStatus && cnDashLastStatus.packages) || [] });
						return false;
					}),
					refreshAlertConfig().then(function() { return true; }).catch(function() { return false; })
				]).then(function(results) {
					// 任一采集失败不记缓存时间：切走再回来立即重试，不拿失败/旧数挡 30 秒
					if (results.indexOf(false) >= 0) { entry.loadedAt = 0; entry.loading = false; }
					else done();
				}, done);
			} else {
				done();
			}
		}

		function switchTab(tabId, forceRefresh) {
			tabButtons.forEach(function(btn) {
				if (btn.getAttribute('data-tab') === tabId) btn.classList.add('active');
				else btn.classList.remove('active');
			});
			panes.forEach(function(p) {
				if (p.getAttribute('data-tab') === tabId) p.classList.add('active');
				else p.classList.remove('active');
			});
			loadTabData(tabId, !!forceRefresh);
		}

		tabDefs.forEach(function(def, idx) {
			var btn = E('button', {
				type: 'button',
				'class': 'tm-tab-btn' + (idx === 0 ? ' active' : ''),
				'data-tab': def.id,
				click: function() { switchTab(def.id, false); }
			}, def.label);
			tabButtons.push(btn);
		});

		var tabsEl = E('div', { 'class': 'tm-tabs', role: 'tablist' }, tabButtons);
		var tabsWrapEl = E('div', { 'class': 'tm-tabs-wrap' }, [tabsEl]);

		function syncTabsOverflowFade() {
			var maxScroll = tabsEl.scrollWidth - tabsEl.clientWidth;
			if (maxScroll <= 4 || tabsEl.scrollLeft >= maxScroll - 4) {
				tabsWrapEl.classList.add('is-scrolled-end');
			} else {
				tabsWrapEl.classList.remove('is-scrolled-end');
			}
		}
		tabsEl.addEventListener('scroll', syncTabsOverflowFade, { passive: true });
		window.addEventListener('resize', syncTabsOverflowFade, { passive: true });
		window.setTimeout(syncTabsOverflowFade, 80);

		// 首屏挂载后异步拉取 Tab 1 Docker 空间、顶部统一告警红点与向导状态（不阻塞首屏渲染）
		var wizardExpanded = false;
		var wizardBodyEl = E('div', { style: 'display:none;margin-top:10px;' });
		var wizardStepsEl = E('div', { 'class': 'tm-wizard-steps' });
		var wizardModeBadgeEl = E('span', { style: 'font-size:12px;font-weight:600;padding:2px 8px;border-radius:12px;background:#e3f2fd;color:#1565c0;' }, t('wizard.mode.checking'));
		var wizardNoticeEl = E('div', { 'class': 'tm-result-slot' });
		var wizardResultEl = E('div', { 'class': 'tm-result-slot' });
		var wizardLanIpEl = E('input', { type: 'text', 'class': 'cbi-input-text', value: lanHost || '', placeholder: '192.168.1.2' });
		var wizardTmPortEl = E('input', { type: 'number', 'class': 'cbi-input-text', value: String(tmPort || '4000') });
		var wizardGfPortEl = E('input', { type: 'number', 'class': 'cbi-input-text', value: String(gfPort || '3000') });
		var wizardRbConfirmEl = E('input', { type: 'text', 'class': 'cbi-input-text', placeholder: 'ROLLBACK', autocomplete: 'off' });
		var wizardRbAckEl = E('input', { type: 'checkbox' });
		var wizardStep4Btn = null;
		var wizardStep5Btn = null;
		var wizardRbBtn = null;

		function renderWizardState(res) {
			var mode = (res && res.mode) ? res.mode : 'unknown';
			var isTakeover = (mode === 'readonly_takeover');
			if (res && res.wizard_needed === true && !wizardExpanded) {
				wizardExpanded = true;
				wizardBodyEl.style.display = 'block';
			}
			wizardModeBadgeEl.textContent = isTakeover ? t('wizard.mode.readonly_takeover') : t('wizard.mode.fresh_install');
			wizardModeBadgeEl.style.background = isTakeover ? '#fff3e0' : '#e8f5e9';
			wizardModeBadgeEl.style.color = isTakeover ? '#e65100' : '#2e7d32';

			var st = (res && res.state) ? res.state : {};
			var stepsObj = st.steps || {};
			var defs = [
				{ id: '1', key: 'preflight', label: t('wizard.step.preflight') },
				{ id: '2', key: 'detect_existing', label: t('wizard.step.detect_existing') },
				{ id: '3', key: 'version_decision', label: t('wizard.step.version_decision') },
				{ id: '4', key: 'generate_config', label: t('wizard.step.generate_config') },
				{ id: '5', key: 'deploy_containers', label: t('wizard.step.deploy_containers') },
				{ id: '6', key: 'health_check', label: t('wizard.step.health_check') }
			];
			wizardStepsEl.innerHTML = '';
			defs.forEach(function(d) {
				var s = stepsObj[d.key] || { status: 'pending', message: '' };
				var cls = 'tm-wizard-step' + (s.status === 'done' ? ' is-done' : (s.status === 'failed' ? ' is-failed' : (s.status === 'blocked' ? ' is-blocked' : '')));
				var icon = s.status === 'done' ? '✓ ' : (s.status === 'failed' ? '✗ ' : (s.status === 'blocked' ? '🔒 ' : '○ '));
				wizardStepsEl.appendChild(E('div', { 'class': cls }, [
					E('div', { style: 'font-weight:600;' }, icon + d.id + '. ' + d.label),
					E('div', { style: 'color:#555;margin-top:4px;word-break:break-word;' }, localizeBackendText(s.message || s.status))
				]));
			});

			wizardNoticeEl.innerHTML = '';
			if (isTakeover) {
				wizardNoticeEl.appendChild(E('div', { 'class': 'alert-message warning', style: 'margin:6px 0;' }, t('wizard.takeover.locked_hint')));
			}
			var vd = st.version_decision || {};
			if (vd.version_notice) {
				wizardNoticeEl.appendChild(E('div', { 'class': vd.version_policy === 'pinned_fallback' ? 'alert-message warning' : 'alert-message notice', style: 'margin:6px 0;' }, vd.version_notice));
			}
			if (wizardStep4Btn) wizardStep4Btn.disabled = isTakeover;
			if (wizardStep5Btn) wizardStep5Btn.disabled = isTakeover;
			if (wizardRbBtn) wizardRbBtn.disabled = isTakeover || !(res && res.can_rollback);
		}

		function refreshWizardStatus() {
			return callWizardStatus().then(function(res) {
				renderWizardState(res || {});
			}).catch(function() {});
		}

		function runWizardStepUI(stepId) {
			wizardResultEl.innerHTML = '';
			wizardResultEl.appendChild(E('p', {}, t('wizard.action.running')));
			var tp = parseInt(wizardTmPortEl.value, 10) || 4000;
			var gp = parseInt(wizardGfPortEl.value, 10) || 3000;
			callWizardStep(String(stepId), String(wizardLanIpEl.value || '').trim(), tp, gp, '', '', false, '', '').then(function(res) {
				if (res && res.task_id) {
					startTaskPolling(res.task_id, wizardResultEl, function() { refreshWizardStatus(); });
				} else {
					wizardResultEl.innerHTML = '';
					var msg = (res && res.ok) ? t('wizard.action.step_ok') : ((res && res.error) || t('wizard.action.step_failed'));
					wizardResultEl.appendChild(E('div', { 'class': (res && res.ok) ? 'alert-message notice' : 'alert-message danger' }, msg));
					if (res && res.state) renderWizardState(res);
					else refreshWizardStatus();
				}
			}).catch(function(err) {
				wizardResultEl.innerHTML = '';
				wizardResultEl.appendChild(E('div', { 'class': 'alert-message danger' }, String(err || t('wizard.action.step_failed'))));
			});
		}

		wizardStep4Btn = E('button', { type: 'button', 'class': 'btn cbi-button cbi-button-action', click: function() { runWizardStepUI('4'); } }, '4. ' + t('wizard.step.generate_config'));
		wizardStep5Btn = E('button', { type: 'button', 'class': 'btn cbi-button cbi-button-action', click: function() { runWizardStepUI('5'); } }, '5. ' + t('wizard.step.deploy_containers'));
		wizardRbBtn = E('button', {
			type: 'button',
			'class': 'btn cbi-button cbi-button-negative',
			click: function() {
				var code = String(wizardRbConfirmEl.value || '').trim();
				var ack = wizardRbAckEl.checked ? 'YES' : '';
				if (code !== 'ROLLBACK' || ack !== 'YES') {
					wizardResultEl.innerHTML = '';
					wizardResultEl.appendChild(E('div', { 'class': 'alert-message warning' }, t('wizard.rollback.confirm_required')));
					return;
				}
				callWizardRollback(code, ack, false, '').then(function(res) {
					wizardResultEl.innerHTML = '';
					wizardResultEl.appendChild(E('div', { 'class': (res && res.ok) ? 'alert-message notice' : 'alert-message danger' }, (res && res.ok) ? t('wizard.rollback.done') : ((res && res.error) || t('wizard.rollback.blocked'))));
					refreshWizardStatus();
				});
			}
		}, t('wizard.rollback.btn'));

		wizardBodyEl.appendChild(wizardStepsEl);
		wizardBodyEl.appendChild(wizardNoticeEl);
		wizardBodyEl.appendChild(E('div', { 'class': 'tm-form-grid', style: 'margin:8px 0;' }, [
			E('div', { 'class': 'tm-field' }, [E('label', {}, 'LAN IP'), wizardLanIpEl]),
			E('div', { 'class': 'tm-field' }, [E('label', {}, 'TeslaMate Port'), wizardTmPortEl]),
			E('div', { 'class': 'tm-field' }, [E('label', {}, 'Grafana Port'), wizardGfPortEl])
		]));
		wizardBodyEl.appendChild(E('div', { 'class': 'tm-actions', style: 'margin:8px 0;' }, [
			E('button', { type: 'button', 'class': 'btn cbi-button', click: function() { runWizardStepUI('1'); } }, '1. ' + t('wizard.step.preflight')),
			E('button', { type: 'button', 'class': 'btn cbi-button', click: function() { runWizardStepUI('2'); } }, '2. ' + t('wizard.step.detect_existing')),
			E('button', { type: 'button', 'class': 'btn cbi-button', click: function() { runWizardStepUI('3'); } }, '3. ' + t('wizard.step.version_decision')),
			wizardStep4Btn,
			wizardStep5Btn,
			E('button', { type: 'button', 'class': 'btn cbi-button', click: function() { runWizardStepUI('6'); } }, '6. ' + t('wizard.step.health_check'))
		]));
		wizardBodyEl.appendChild(E('div', { 'class': 'tm-danger-row', style: 'margin-top:10px;border-top:1px dashed #ef9a9a;padding-top:10px;' }, [
			E('div', { 'class': 'tm-field' }, [
				E('label', {}, t('wizard.rollback.confirm_label')),
				wizardRbConfirmEl
			]),
			E('label', { style: 'display:inline-flex;align-items:center;gap:6px;font-size:13px;' }, [wizardRbAckEl, t('wizard.rollback.ack_label')]),
			wizardRbBtn
		]));
		wizardBodyEl.appendChild(wizardResultEl);

		var wizardSection = E('div', { 'class': 'tm-wizard-card' }, [
			E('div', { style: 'display:flex;justify-content:space-between;align-items:center;flex-wrap:wrap;gap:8px;' }, [
				E('div', { style: 'display:flex;align-items:center;gap:8px;flex-wrap:wrap;' }, [
					E('strong', {}, t('wizard.page.title')),
					wizardModeBadgeEl
				]),
				E('button', {
					type: 'button',
					'class': 'btn cbi-button',
					click: function() {
						wizardExpanded = !wizardExpanded;
						wizardBodyEl.style.display = wizardExpanded ? 'block' : 'none';
						if (wizardExpanded) refreshWizardStatus();
					}
				}, t('wizard.page.toggle_btn'))
			]),
			wizardBodyEl
		]);
		// 移动端软键盘防遮挡：输入框获焦时平滑滚动居中
		wizardSection.addEventListener('focusin', function(ev) {
			var target = ev && ev.target;
			if (target && (target.tagName === 'INPUT' || target.tagName === 'SELECT' || target.tagName === 'TEXTAREA')) {
				window.setTimeout(function() {
					try { target.scrollIntoView({ behavior: 'smooth', block: 'center' }); } catch (e) {}
				}, 220);
			}
		});

		window.setTimeout(function() {
			refreshDockerDisk();
			refreshAlertStatus();
			refreshWizardStatus();
		}, 50);

		// 刷新页面后自动恢复活跃后台任务进度（通过 task_list）
		var activeTaskBanner = E('div', { 'class': 'tm-active-tasks-bar' });
		var taskTargetMap = {
			backup: { tab: 'backup', box: backupTaskBox, onDone: function() { refreshBackupList(); } },
			bundle_export: { tab: 'backup', box: bundleExpTaskBox, onDone: function(ok) { if (ok && refreshBundlesFn) refreshBundlesFn(); } },
			bundle_import: { tab: 'backup', box: impTaskBox },
			upgrade: { tab: 'upgrade', box: upgradeTaskBox, onDone: function() { refreshBackupList(); } },
			rollback: { tab: 'upgrade', box: rollbackResultBox },
			self_update: { tab: 'upgrade', box: selfUpdateBox, onDone: function(ok) {
				if (ok) showSelfUpdateRefreshHint();
			} },
			self_update_check: { tab: 'upgrade', box: selfUpdateBox, onDone: function(ok, finalRes) {
				if (finalRes && finalRes.result) renderSelfUpdateCheckResult(finalRes.result);
			} },
			check_update: { tab: 'upgrade', box: updateResultBox, onDone: function(ok, finalRes) {
				if (finalRes && finalRes.result) renderCheckUpdateResult(finalRes.result);
			} },
			port_change: { tab: 'settings', box: portResultBox, onDone: function(ok, finalRes) {
				if (ok && finalRes && finalRes.result) {
					updateEntryLinks(lanHost, finalRes.result.teslamate_port || tmPort, finalRes.result.grafana_port || gfPort);
				}
			} },
			apply_zh: { tab: 'settings', box: zhResultBox, onDone: function() { refreshDashboardState(); } },
			cn_dashboards: { tab: 'settings', box: cnDashTaskBox, onDone: function() { refreshDashboardState(); } },
			diag_bundle: { tab: 'status', box: diagTaskBox, onDone: function(ok, finalRes) {
				if (ok && finalRes && finalRes.result && finalRes.result.file) {
					var df = finalRes.result.file;
					var dlUrl = '/cgi-bin/teslamate-transfer?action=download_diag&file=' + encodeURIComponent(df);
					diagTaskBox.appendChild(E('div', { 'class': 'tm-actions', style: 'margin-top:8px;' }, [
						E('a', { 'class': 'btn cbi-button cbi-button-action', href: dlUrl }, t('ui.diag.download_btn', { file: df, size: formatBytes(finalRes.result.size_bytes) })),
						E('span', { style: 'font-size:12px;color:#555;' }, 'SHA256: ' + textOrUnknown(finalRes.result.sha256))
					]));
				}
			} },
			docker_prune: { tab: 'status', box: dockerPruneTaskBox, onDone: function(ok, finalRes) {
				if (ok) renderDockerPruneComparison(finalRes);
				refreshDockerDisk();
			} },
			wizard_deploy: { tab: 'status', box: wizardResultEl, onDone: function() {
				refreshWizardStatus();
			} }
		};

		// 异地备份模块 异地加密包备份卡片（rclone copy only，配置脱敏展示，走 task-runner 异步轮询）
		var offsiteExpanded = false;
		var offsiteStatusEl = E('div', { style: 'font-size:12px;color:#444;margin-bottom:8px;' }, t('offsite.status.idle'));
		var offsiteResultEl = E('div', { style: 'margin-top:8px;' });
		var offsiteConfigPreEl = E('pre', { style: 'display:none;max-height:200px;overflow:auto;background:#f7f9fc;border:1px solid #d9e2ec;border-radius:4px;padding:8px;font-size:12px;white-space:pre-wrap;word-break:break-all;margin-top:8px;' });
		var offsiteRemoteInput = E('input', { type: 'text', 'class': 'cbi-input-text', placeholder: 'remote:teslamate-backups', style: 'min-width:220px;' });
		var offsiteDryRunCb = E('input', { type: 'checkbox' });
		function refreshOffsiteStatus() {
			return callOffsiteStatus().then(function(res) {
				if (!res) return;
				if (!res.rclone_available) {
					offsiteStatusEl.textContent = t('offsite.status.missing_rclone');
				} else {
					offsiteStatusEl.textContent = t('offsite.status.summary', {
						perm: textOrUnknown(res.rclone_conf_perm),
						bundle: res.latest_bundle_found ? res.latest_bundle : t('offsite.status.no_bundle'),
						policy: textOrUnknown(res.retention_policy)
					});
				}
				if (res.remote && !offsiteRemoteInput.value) {
					offsiteRemoteInput.value = res.remote;
				}
			}).catch(function() {});
		}
		var offsiteBodyEl = E('div', { style: 'display:none;margin-top:10px;' }, [
			offsiteStatusEl,
			E('div', { 'class': 'tm-actions' }, [
				offsiteRemoteInput,
				E('label', { style: 'display:inline-flex;align-items:center;gap:4px;font-size:12px;' }, [
					offsiteDryRunCb,
					t('offsite.upload.dry_run')
				]),
				E('button', {
					type: 'button',
					'class': 'btn cbi-button cbi-button-apply',
					click: function() {
						offsiteResultEl.innerHTML = '';
						offsiteResultEl.appendChild(E('div', { 'class': 'alert-message notice' }, t('offsite.upload.running')));
						callOffsiteUpload(offsiteRemoteInput.value.trim(), '', !!offsiteDryRunCb.checked).then(function(res) {
							res = res || {};
							if (!res.ok || !res.task_id) {
								offsiteResultEl.innerHTML = '';
								offsiteResultEl.appendChild(E('div', { 'class': 'alert-message danger' }, (res && (res.error || res.message)) || t('offsite.upload.failed')));
								refreshOffsiteStatus();
								return;
							}
							startTaskPolling(res.task_id, offsiteResultEl, function() {
								refreshOffsiteStatus();
							});
						}).catch(function(err) {
							offsiteResultEl.innerHTML = '';
							offsiteResultEl.appendChild(E('div', { 'class': 'alert-message danger' }, String(err || t('offsite.upload.failed'))));
						});
					}
				}, t('offsite.upload.btn')),
				E('button', {
					type: 'button',
					'class': 'btn cbi-button',
					click: function() {
						callOffsiteConfigGet().then(function(res) {
							offsiteConfigPreEl.style.display = 'block';
							var lines = [
								'rclone.conf: ' + textOrUnknown(res && res.rclone_conf_path) + ' (perm: ' + textOrUnknown(res && res.rclone_conf_perm) + ')',
								'mode: ' + textOrUnknown(res && res.upload_mode),
								(res && res.sanitized_config) ? res.sanitized_config : t('offsite.config.empty')
							];
							offsiteConfigPreEl.textContent = lines.join('\n');
						}).catch(function(err) {
							offsiteConfigPreEl.style.display = 'block';
							offsiteConfigPreEl.textContent = String(err || t('offsite.config.error'));
						});
					}
				}, t('offsite.config.view_btn'))
			]),
			E('div', { style: 'font-size:12px;color:#666;margin-top:4px;' }, t('offsite.retention.hint')),
			offsiteConfigPreEl,
			offsiteResultEl
		]);
		var offsiteSection = E('div', { 'class': 'cbi-section', style: 'margin:10px 0;padding:10px 12px;border:1px solid #d9e2ec;border-radius:6px;background:#fafcff;' }, [
			E('div', { style: 'display:flex;justify-content:space-between;align-items:center;flex-wrap:wrap;gap:8px;' }, [
				E('strong', {}, t('offsite.page.title')),
				E('button', {
					type: 'button',
					'class': 'btn cbi-button',
					click: function() {
						offsiteExpanded = !offsiteExpanded;
						offsiteBodyEl.style.display = offsiteExpanded ? 'block' : 'none';
						if (offsiteExpanded) refreshOffsiteStatus();
					}
				}, t('offsite.page.toggle_btn'))
			]),
			E('p', { style: 'font-size:12px;color:#666;margin:6px 0 0;' }, t('offsite.page.untested_notice')),
			offsiteBodyEl
		]);

		taskTargetMap.offsite_upload = {
			tab: 'status',
			box: offsiteResultEl,
			onResume: function() {
				offsiteExpanded = true;
				offsiteBodyEl.style.display = 'block';
			},
			onDone: function() {
				refreshOffsiteStatus();
			}
		};

		function resumeActiveTasks(listRes) {
			var tasks = (listRes && Array.isArray(listRes.tasks)) ? listRes.tasks : [];
			var running = tasks.filter(function(item) { return item && item.state === 'running' && item.task_id; });
			if (running.length === 0) return;

			running.forEach(function(item) {
				var target = taskTargetMap[item.type] || { tab: 'status', box: diagTaskBox };
				if (target.onResume) target.onResume();
				var rowEl = E('div', { 'class': 'alert-message notice', style: 'display:flex;justify-content:space-between;align-items:center;flex-wrap:wrap;gap:8px;margin-bottom:6px;' }, [
					E('span', {}, t('ui.task.active_banner', { type: textOrUnknown(item.type), id: textOrUnknown(item.task_id), start: textOrUnknown(item.started_at) })),
					E('button', {
						type: 'button',
						'class': 'btn cbi-button',
						click: function() { switchTab(target.tab, false); }
					}, t('ui.task.jump_tab'))
				]);
				activeTaskBanner.appendChild(rowEl);
				startTaskPolling(item.task_id, target.box, function(ok, finalRes) {
					if (rowEl && rowEl.parentNode) rowEl.parentNode.removeChild(rowEl);
					if (target.onDone) target.onDone(ok, finalRes);
				});
			});
		}
		resumeActiveTasks(taskListData);

		var langSelectEl = E('select', {
			'class': 'cbi-input-select',
			style: 'width:auto;min-width:140px;font-size:13px;',
			change: function(ev) {
				var v = ev.target.value;
				try {
					if (window.localStorage) {
						if (v === 'auto') window.localStorage.removeItem(I18N_STORAGE_KEY);
						else window.localStorage.setItem(I18N_STORAGE_KEY, v);
					}
				} catch (e) {}
				window.location.reload();
			}
		}, [
			E('option', { value: 'auto', selected: I18N_PREF === 'auto' ? 'selected' : null }, t('ui.lang.auto')),
			E('option', { value: 'zh', selected: I18N_PREF === 'zh' ? 'selected' : null }, t('ui.lang.zh')),
			E('option', { value: 'en', selected: I18N_PREF === 'en' ? 'selected' : null }, t('ui.lang.en'))
		]);

		return E('div', { 'class': 'cbi-map tm-panel' }, [
			makeInlineStyles(),
			E('div', { style: 'display:flex;justify-content:space-between;align-items:center;flex-wrap:wrap;gap:8px;' }, [
				E('div', { style: 'display:flex;align-items:center;flex-wrap:wrap;gap:8px;' }, [
					E('h2', { style: 'margin:0;' }, t('overview.page.title')),
					toolVersionBadgeEl
				]),
				E('div', { style: 'display:flex;align-items:center;flex-wrap:wrap;gap:8px;' }, [
					alertHeaderPill,
					E('label', { style: 'font-size:13px;font-weight:600;' }, t('ui.lang.label') + ':'),
					langSelectEl
				])
			]),
			E('div', { 'class': 'cbi-map-descr' }, t('ui.header.subtitle')),
			pageStaleEl,
			alertCenterPanel,
			E('div', { 'class': 'alert-message warning', style: 'margin-bottom:10px;' }, [
				E('p', {}, t('ui.header.security_banner'))
			]),
			depsBanner,
			wizardSection,
			offsiteSection,
			activeTaskBanner,
			tabsWrapEl,
			E('div', { 'class': 'tm-tab-stage' }, panes)
		]);
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
