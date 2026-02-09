/* 419Proxy Admin Panel - Enhanced Frontend Application */
'use strict';

// ─── State ──────────────────────────────────────────────────────────────────
var statusData = null;
var configFiles = {};
var refreshInterval = null;
var logInterval = null;
var csrfToken = '';
var sitesData = null;
var editingSiteFilename = null;
var confirmCallback = null;
var previewDebounceTimer = null;

// ─── Navigation ─────────────────────────────────────────────────────────────
document.querySelectorAll('[data-page]').forEach(function(link) {
  link.addEventListener('click', function(e) {
    e.preventDefault();
    var page = this.dataset.page;
    navigateToPage(page);
  });
});

function navigateToPage(page) {
  document.querySelectorAll('.page').forEach(function(p) { p.classList.remove('active'); });
  document.querySelectorAll('#sidebar a').forEach(function(a) { a.classList.remove('active'); });
  var pageEl = document.getElementById('page-' + page);
  if (pageEl) pageEl.classList.add('active');
  var navLink = document.querySelector('#sidebar a[data-page="' + page + '"]');
  if (navLink) navLink.classList.add('active');
  // Load data for specific pages
  if (page === 'sites') loadSites();
  if (page === 'config') loadConfigs();
  if (page === 'logs') loadLogs();
  if (page === 'ssl') { loadSSL(); loadAcmeSettings(); loadAcmeRenewStatus(); }
  if (page === 'network') loadNetwork();
  if (page === 'config-source') loadConfigSource();
  if (page === 'system') loadLogging();
}

// ─── API Helpers ────────────────────────────────────────────────────────────
function apiFetch(url, opts) {
  if (!opts) opts = {};
  var headers = { 'Content-Type': 'application/json' };
  if (opts.headers) {
    for (var k in opts.headers) {
      if (opts.headers.hasOwnProperty(k)) headers[k] = opts.headers[k];
    }
  }
  if (csrfToken && opts.method && opts.method.toUpperCase() === 'POST') {
    headers['X-CSRF-Token'] = csrfToken;
  }
  return fetch(url, {
    method: opts.method || 'GET',
    headers: headers,
    body: opts.body || undefined
  }).then(function(resp) {
    // Capture CSRF token from response
    var token = resp.headers.get('X-CSRF-Token');
    if (token) csrfToken = token;
    if (resp.status === 401) {
      window.location.href = '/login';
      return null;
    }
    if (resp.status === 429) {
      toast('Rate limited. Please wait a moment and try again.', 'error');
      return null;
    }
    return resp.json();
  }).catch(function(e) {
    toast('Connection error: ' + e.message, 'error');
    return null;
  });
}

function apiPost(url, body) {
  var opts = { method: 'POST' };
  if (body) opts.body = JSON.stringify(body);
  return apiFetch(url, opts).then(function(data) {
    if (data) {
      if (data.success !== undefined) {
        toast(data.output || (data.success ? 'OK' : 'Failed'), data.success ? 'success' : 'error');
      } else {
        toast(JSON.stringify(data), 'info');
      }
      // Refresh status after actions
      setTimeout(refreshStatus, 500);
    }
    return data;
  });
}

// ─── Toast Notifications ────────────────────────────────────────────────────
function toast(msg, type) {
  if (!type) type = 'info';
  var container = document.getElementById('toast-container');
  var el = document.createElement('div');
  el.className = 'toast ' + type;
  el.textContent = msg.length > 200 ? msg.substring(0, 200) + '...' : msg;
  container.appendChild(el);
  setTimeout(function() {
    el.classList.add('toast-out');
    setTimeout(function() { el.remove(); }, 300);
  }, 4000);
}

// ─── Confirm Modal ──────────────────────────────────────────────────────────
function showConfirm(msg, callback) {
  confirmCallback = callback;
  document.getElementById('confirm-message').textContent = msg;
  document.getElementById('confirm-modal-overlay').style.display = '';
}

function closeConfirm() {
  confirmCallback = null;
  document.getElementById('confirm-modal-overlay').style.display = 'none';
}

function executeConfirm() {
  var cb = confirmCallback;
  closeConfirm();
  if (typeof cb === 'function') cb();
}

// Legacy compatibility
function confirmAction(url, msg) {
  showConfirm(msg, function() { apiPost(url); });
}

// Close modals on overlay click
document.addEventListener('click', function(e) {
  if (e.target.id === 'confirm-modal-overlay') closeConfirm();
  if (e.target.id === 'site-modal-overlay') closeSiteModal();
});

// Close modals on Escape key
document.addEventListener('keydown', function(e) {
  if (e.key === 'Escape') {
    if (document.getElementById('confirm-modal-overlay').style.display !== 'none') {
      closeConfirm();
    } else if (document.getElementById('site-modal-overlay').style.display !== 'none') {
      closeSiteModal();
    }
  }
});

// ─── Dashboard ──────────────────────────────────────────────────────────────
function refreshStatus() {
  apiFetch('/api/status').then(function(data) {
    if (!data) return;
    statusData = data;

    // Uptime
    document.getElementById('val-uptime').textContent = data.uptime || '--';

    // CPU
    var load = data.cpu ? data.cpu.load : null;
    document.getElementById('val-cpu').textContent = load
      ? load['1min'] + ' / ' + load['5min'] + ' / ' + load['15min']
      : '--';

    // Memory
    var mem = data.memory;
    if (mem) {
      document.getElementById('val-memory').textContent = mem.used_mb + ' / ' + mem.total_mb + ' MB';
      document.getElementById('bar-memory').style.width = mem.percent + '%';
      document.getElementById('bar-memory').style.background =
        mem.percent > 90 ? 'var(--red)' : mem.percent > 70 ? 'var(--yellow)' : 'var(--accent)';
    }

    // Nginx
    var nx = data.nginx;
    if (nx) {
      document.getElementById('val-nginx').textContent = nx.running ? 'Running' : 'Stopped';
      document.getElementById('val-nginx').style.color = nx.running ? 'var(--green)' : 'var(--red)';
      document.getElementById('val-connections').textContent =
        (nx.connections && nx.connections.active !== undefined) ? nx.connections.active : '--';
      document.getElementById('val-config').textContent = nx.config_valid ? 'Valid' : 'ERROR';
      document.getElementById('val-config').style.color = nx.config_valid ? 'var(--green)' : 'var(--red)';
      // Service card
      setBadge('svc-nginx-badge', nx.running);
      var nginxInfo = 'Workers: ' + nx.workers + ', PID: ' + (nx.pid || '--');
      if (nx.connections && nx.connections.active !== undefined) {
        nginxInfo += ', Connections: ' + nx.connections.active;
      }
      document.getElementById('svc-nginx-info').textContent = nginxInfo;
    }

    // Config source
    var cs = data.config_source;
    if (cs) {
      var csText = cs.protocol.toUpperCase();
      if (cs.protocol === 'nfs' && cs.nfs_server) {
        csText += ': ' + cs.nfs_server + ':' + cs.nfs_path;
      } else if (cs.protocol !== 'nfs') {
        csText += ' (configured)';
      }
      document.getElementById('val-nfs').textContent = csText || 'Not configured';
      document.getElementById('val-nfs').style.color = cs.nfs_server || cs.protocol !== 'nfs' ? 'var(--text)' : 'var(--yellow)';
    } else {
      // Fallback to old NFS data
      var nfs = data.nfs;
      if (nfs) {
        document.getElementById('val-nfs').textContent =
          nfs.server ? nfs.server + ':' + nfs.path : 'Not configured';
        document.getElementById('val-nfs').style.color = nfs.server ? 'var(--text)' : 'var(--yellow)';
      }
    }

    // Dropbear
    var db = data.dropbear;
    if (db) {
      setBadge('svc-dropbear-badge', db.running);
      document.getElementById('svc-dropbear-info').textContent = 'PID: ' + (db.pid || '--');
    }

    // Firewall
    var fw = data.firewall;
    if (fw) {
      document.getElementById('val-firewall').textContent = fw.active ? 'Active' : 'Inactive';
      document.getElementById('val-firewall').style.color = fw.active ? 'var(--green)' : 'var(--red)';
      setBadge('svc-firewall-badge', fw.active);
      document.getElementById('svc-firewall-info').textContent = 'Chains: ' + (fw.chain_count || '--');
    }
  });
}

function setBadge(id, running) {
  var el = document.getElementById(id);
  if (!el) return;
  el.textContent = running ? 'Running' : 'Stopped';
  el.className = 'badge ' + (running ? 'running' : 'stopped');
}

// ─── Sites Page ─────────────────────────────────────────────────────────────
function loadSites() {
  apiFetch('/api/sites').then(function(data) {
    if (!data) return;
    sitesData = data;
    renderSiteCards(data);
    updateDashboardSitesOverview(data);
  });
}

function renderSiteCards(data) {
  var grid = document.getElementById('sites-grid');
  var sites = data.sites || [];
  var legacyFiles = data.legacy_files || [];

  if (sites.length === 0 && legacyFiles.length === 0) {
    grid.innerHTML =
      '<div class="empty-state">' +
        '<div class="empty-state-title">No sites configured</div>' +
        '<div class="empty-state-desc">Create your first site to start proxying traffic.</div>' +
        '<button class="btn btn-accent" onclick="openSiteModal()">+ Add Site</button>' +
      '</div>';
    document.getElementById('legacy-section').style.display = 'none';
    return;
  }

  var html = '';
  for (var i = 0; i < sites.length; i++) {
    var site = sites[i];
    var domains = site.domains || [];
    var primaryDomain = domains[0] || site.filename;
    var extraDomains = domains.length > 1 ? domains.slice(1) : [];
    var siteType = site.type || 'proxy';
    var isDisabled = !site.enabled;

    html += '<div class="site-card' + (isDisabled ? ' site-disabled' : '') + '">';

    // Header
    html += '<div class="site-card-header">';
    html += '<div>';
    html += '<div class="site-card-domain">' + esc(primaryDomain) + '</div>';
    if (extraDomains.length > 0) {
      html += '<div class="site-card-domain-extra">+ ' + esc(extraDomains.join(', ')) + '</div>';
    }
    html += '</div>';
    html += '<div class="site-card-badges">';
    if (isDisabled) {
      html += '<span class="disabled-badge">Disabled</span>';
    }
    if (site.ssl) {
      html += '<span class="ssl-indicator">SSL</span>';
    }
    html += '<span class="type-badge type-badge-' + esc(siteType) + '">' + esc(siteType) + '</span>';
    html += '</div>';
    html += '</div>';

    // Body
    html += '<div class="site-card-body">';
    if (siteType === 'proxy' && site.backend) {
      html += '<div class="site-card-detail">';
      html += '<span class="site-card-detail-label">&rarr;</span>';
      html += '<span class="site-card-detail-value">' + esc(site.backend) + '</span>';
      html += '</div>';
      if (site.websocket) {
        html += '<div class="site-card-detail">';
        html += '<span class="site-card-detail-label">&harr;</span>';
        html += '<span class="site-card-detail-value">WebSocket enabled</span>';
        html += '</div>';
      }
    } else if (siteType === 'static' && site.root) {
      html += '<div class="site-card-detail">';
      html += '<span class="site-card-detail-label">&lfloor;</span>';
      html += '<span class="site-card-detail-value">' + esc(site.root) + '</span>';
      html += '</div>';
    } else if (siteType === 'redirect' && site.redirect_target) {
      html += '<div class="site-card-detail">';
      html += '<span class="site-card-detail-label">&rArr;</span>';
      html += '<span class="site-card-detail-value">' + esc(site.redirect_code || '301') + ' &rarr; ' + esc(site.redirect_target) + '</span>';
      html += '</div>';
    }
    if (site.max_body_size && site.max_body_size !== '1m') {
      html += '<div class="site-card-detail">';
      html += '<span class="site-card-detail-label">&uarr;</span>';
      html += '<span class="site-card-detail-value">Max upload: ' + esc(site.max_body_size) + '</span>';
      html += '</div>';
    }
    html += '</div>';

    // Actions
    html += '<div class="site-card-actions">';
    html += '<button class="btn btn-sm btn-secondary" onclick="openSiteModal(' + esc(JSON.stringify(JSON.stringify(site))) + ')">Edit</button>';
    html += '<div class="site-card-spacer"></div>';
    html += '<label class="toggle-switch" title="' + (site.enabled ? 'Disable' : 'Enable') + ' site">';
    html += '<input type="checkbox"' + (site.enabled ? ' checked' : '') + ' onchange="toggleSite(\'' + esc(site.filename) + '\')">';
    html += '<span class="toggle-slider"></span>';
    html += '</label>';
    html += '<button class="btn btn-sm btn-danger" onclick="deleteSite(\'' + esc(site.filename) + '\', \'' + esc(primaryDomain) + '\')">Delete</button>';
    html += '</div>';

    html += '</div>';
  }

  grid.innerHTML = html;

  // Legacy files
  var legacySection = document.getElementById('legacy-section');
  var legacyList = document.getElementById('legacy-list');
  if (legacyFiles.length > 0) {
    legacySection.style.display = '';
    var legacyHtml = '';
    for (var j = 0; j < legacyFiles.length; j++) {
      var lf = legacyFiles[j];
      legacyHtml += '<div class="legacy-card">';
      legacyHtml += '<div>';
      legacyHtml += '<div class="legacy-card-name">' + esc(lf.filename || lf) + '</div>';
      if (lf.domains && lf.domains.length > 0) {
        legacyHtml += '<div class="legacy-card-domains">' + esc(lf.domains.join(', ')) + '</div>';
      }
      legacyHtml += '</div>';
      legacyHtml += '<button class="legacy-card-action" onclick="openLegacyInEditor(\'' + esc(lf.filename || lf) + '\')">Edit in Config Editor</button>';
      legacyHtml += '</div>';
    }
    legacyList.innerHTML = legacyHtml;
  } else {
    legacySection.style.display = 'none';
  }
}

function updateDashboardSitesOverview(data) {
  var container = document.getElementById('dashboard-sites-overview');
  var grid = document.getElementById('sites-overview-grid');
  if (!data || !data.sites) {
    container.style.display = 'none';
    return;
  }
  var sites = data.sites;
  var total = sites.length;
  var active = 0;
  var withSSL = 0;
  var proxyCount = 0;
  var staticCount = 0;
  var redirectCount = 0;

  for (var i = 0; i < sites.length; i++) {
    if (sites[i].enabled) active++;
    if (sites[i].ssl) withSSL++;
    var t = sites[i].type || 'proxy';
    if (t === 'proxy') proxyCount++;
    else if (t === 'static') staticCount++;
    else if (t === 'redirect') redirectCount++;
  }

  if (total === 0) {
    container.style.display = 'none';
    return;
  }

  container.style.display = '';
  grid.innerHTML =
    '<div class="stat-card"><div class="stat-label">Total Sites</div><div class="stat-value">' + total + '</div></div>' +
    '<div class="stat-card"><div class="stat-label">Active</div><div class="stat-value" style="color:var(--green)">' + active + '</div></div>' +
    '<div class="stat-card"><div class="stat-label">With SSL</div><div class="stat-value" style="color:var(--accent)">' + withSSL + '</div></div>' +
    (proxyCount > 0 ? '<div class="stat-card"><div class="stat-label">Proxy</div><div class="stat-value">' + proxyCount + '</div></div>' : '') +
    (staticCount > 0 ? '<div class="stat-card"><div class="stat-label">Static</div><div class="stat-value">' + staticCount + '</div></div>' : '') +
    (redirectCount > 0 ? '<div class="stat-card"><div class="stat-label">Redirect</div><div class="stat-value">' + redirectCount + '</div></div>' : '');
}

function openLegacyInEditor(filename) {
  navigateToPage('config');
  // After configs load, select the file
  setTimeout(function() {
    var select = document.getElementById('config-file-select');
    if (select) {
      for (var i = 0; i < select.options.length; i++) {
        if (select.options[i].value === filename || select.options[i].value.indexOf(filename) !== -1) {
          select.selectedIndex = i;
          loadConfigFile();
          break;
        }
      }
    }
  }, 500);
}

// ─── Site Modal ─────────────────────────────────────────────────────────────
function openSiteModal(existingSiteJson) {
  var site = null;
  if (existingSiteJson) {
    try { site = JSON.parse(existingSiteJson); } catch(e) { /* ignore */ }
  }

  editingSiteFilename = site ? site.filename : null;
  document.getElementById('site-modal-title').textContent = site ? 'Edit Site' : 'Add Site';
  document.getElementById('site-save-btn').textContent = site ? 'Save Changes' : 'Create Site';

  // Reset form
  var siteType = (site && site.type) ? site.type : 'proxy';
  switchSiteType(siteType);

  document.getElementById('site-domains').value = site ? (site.domains || []).join(' ') : '';
  document.getElementById('site-backend').value = site ? (site.backend || '') : '';
  document.getElementById('site-websocket').checked = site ? !!site.websocket : false;
  document.getElementById('site-max-body').value = site ? (site.max_body_size || '100m') : '100m';
  document.getElementById('site-root').value = site ? (site.root || '') : '';
  document.getElementById('site-redirect-code').value = site ? (site.redirect_code || '301') : '301';
  document.getElementById('site-redirect-target').value = site ? (site.redirect_target || '') : '';
  document.getElementById('site-custom-directives').value = site ? (site.custom_directives || '') : '';

  // Populate SSL cert dropdown
  populateSSLDropdown(site);

  // Reset preview
  document.getElementById('site-config-preview').textContent = 'Fill in the form above to see the generated nginx configuration.';

  // Show modal
  document.getElementById('site-modal-overlay').style.display = '';

  // Focus domains field
  setTimeout(function() { document.getElementById('site-domains').focus(); }, 100);
}

function closeSiteModal() {
  document.getElementById('site-modal-overlay').style.display = 'none';
  editingSiteFilename = null;
}

function populateSSLDropdown(existingSite) {
  var select = document.getElementById('site-ssl-cert');
  select.innerHTML = '<option value="">No SSL (HTTP only)</option>';

  var certs = (sitesData && sitesData.available_certs) ? sitesData.available_certs : [];
  for (var i = 0; i < certs.length; i++) {
    var cert = certs[i];
    var opt = document.createElement('option');
    opt.value = cert.cert_path || cert.name || cert;
    opt.textContent = cert.name || cert.cert_path || cert;
    select.appendChild(opt);
  }

  // Set value if editing
  if (existingSite && existingSite.ssl && existingSite.ssl_cert) {
    select.value = existingSite.ssl_cert;
    // If not found in list, add it
    if (!select.value) {
      var extraOpt = document.createElement('option');
      extraOpt.value = existingSite.ssl_cert;
      extraOpt.textContent = existingSite.ssl_cert;
      select.appendChild(extraOpt);
      select.value = existingSite.ssl_cert;
    }
  }
}

function switchSiteType(type) {
  // Update buttons
  document.querySelectorAll('.template-btn').forEach(function(btn) {
    btn.classList.toggle('active', btn.dataset.type === type);
  });

  // Show/hide fields
  document.querySelectorAll('.site-type-fields').forEach(function(el) { el.style.display = 'none'; });
  var target = document.getElementById('site-fields-' + type);
  if (target) target.style.display = '';

  // Trigger preview update
  schedulePreview();
}

function getCurrentSiteType() {
  var active = document.querySelector('.template-btn.active');
  return active ? active.dataset.type : 'proxy';
}

// ─── Site Config Preview ────────────────────────────────────────────────────
function schedulePreview() {
  if (previewDebounceTimer) clearTimeout(previewDebounceTimer);
  previewDebounceTimer = setTimeout(previewSiteConfig, 600);
}

function previewSiteConfig() {
  var type = getCurrentSiteType();
  var domains = document.getElementById('site-domains').value.trim();
  if (!domains) {
    document.getElementById('site-config-preview').textContent = 'Enter a domain name to see the preview.';
    return;
  }

  var params = 'type=' + encodeURIComponent(type) + '&domains=' + encodeURIComponent(domains);

  if (type === 'proxy') {
    var backend = document.getElementById('site-backend').value.trim();
    if (backend) params += '&backend=' + encodeURIComponent(backend);
    params += '&websocket=' + (document.getElementById('site-websocket').checked ? '1' : '0');
    params += '&max_body_size=' + encodeURIComponent(document.getElementById('site-max-body').value || '100m');
  } else if (type === 'static') {
    var root = document.getElementById('site-root').value.trim();
    if (root) params += '&root=' + encodeURIComponent(root);
  } else if (type === 'redirect') {
    params += '&redirect_code=' + encodeURIComponent(document.getElementById('site-redirect-code').value);
    var target = document.getElementById('site-redirect-target').value.trim();
    if (target) params += '&redirect_target=' + encodeURIComponent(target);
  }

  var sslCert = document.getElementById('site-ssl-cert').value;
  if (sslCert) params += '&ssl_cert=' + encodeURIComponent(sslCert);

  var custom = document.getElementById('site-custom-directives').value.trim();
  if (custom) params += '&custom_directives=' + encodeURIComponent(custom);

  document.getElementById('site-config-preview').textContent = 'Generating preview...';

  apiFetch('/api/sites/preview?' + params).then(function(data) {
    if (data && data.config) {
      document.getElementById('site-config-preview').textContent = data.config;
    } else if (data && data.error) {
      document.getElementById('site-config-preview').textContent = 'Error: ' + data.error;
    }
  });
}

// Attach preview triggers to form fields
(function() {
  var fields = [
    'site-domains', 'site-backend', 'site-max-body', 'site-root',
    'site-redirect-target', 'site-custom-directives'
  ];
  for (var i = 0; i < fields.length; i++) {
    var el = document.getElementById(fields[i]);
    if (el) el.addEventListener('input', schedulePreview);
  }
  var selects = ['site-ssl-cert', 'site-redirect-code'];
  for (var j = 0; j < selects.length; j++) {
    var sel = document.getElementById(selects[j]);
    if (sel) sel.addEventListener('change', schedulePreview);
  }
  var checks = ['site-websocket'];
  for (var k = 0; k < checks.length; k++) {
    var chk = document.getElementById(checks[k]);
    if (chk) chk.addEventListener('change', schedulePreview);
  }
})();

// ─── Save Site ──────────────────────────────────────────────────────────────
function saveSite() {
  var type = getCurrentSiteType();
  var domainsStr = document.getElementById('site-domains').value.trim();
  if (!domainsStr) {
    toast('Domain name is required', 'error');
    document.getElementById('site-domains').focus();
    return;
  }

  var domains = domainsStr.split(/\s+/);
  var sslCert = document.getElementById('site-ssl-cert').value;

  var payload = {
    type: type,
    domains: domains,
    ssl_cert: sslCert || ''
  };

  if (type === 'proxy') {
    var backend = document.getElementById('site-backend').value.trim();
    if (!backend) {
      toast('Backend URL is required for proxy sites', 'error');
      document.getElementById('site-backend').focus();
      return;
    }
    payload.backend = backend;
    payload.websocket = document.getElementById('site-websocket').checked;
    payload.max_body_size = document.getElementById('site-max-body').value.trim() || '100m';
  } else if (type === 'static') {
    var root = document.getElementById('site-root').value.trim();
    if (!root) {
      toast('Root path is required for static sites', 'error');
      document.getElementById('site-root').focus();
      return;
    }
    payload.root = root;
  } else if (type === 'redirect') {
    var target = document.getElementById('site-redirect-target').value.trim();
    if (!target) {
      toast('Target URL is required for redirect sites', 'error');
      document.getElementById('site-redirect-target').focus();
      return;
    }
    payload.redirect_code = document.getElementById('site-redirect-code').value;
    payload.redirect_target = target;
  }

  var custom = document.getElementById('site-custom-directives').value.trim();
  if (custom) payload.custom_directives = custom;

  var url;
  if (editingSiteFilename) {
    payload.filename = editingSiteFilename;
    url = '/api/sites/update';
  } else {
    url = '/api/sites/create';
  }

  var saveBtn = document.getElementById('site-save-btn');
  saveBtn.disabled = true;
  saveBtn.textContent = 'Saving...';

  var opts = { method: 'POST', body: JSON.stringify(payload) };
  apiFetch(url, opts).then(function(data) {
    saveBtn.disabled = false;
    saveBtn.textContent = editingSiteFilename ? 'Save Changes' : 'Create Site';
    if (data) {
      if (data.success) {
        toast(data.output || 'Site saved successfully', 'success');
        closeSiteModal();
        loadSites();
        setTimeout(refreshStatus, 500);
      } else {
        toast(data.output || 'Failed to save site', 'error');
      }
    }
  });
}

// ─── Delete Site ────────────────────────────────────────────────────────────
function deleteSite(filename, displayName) {
  showConfirm('Delete site "' + displayName + '"? This will remove the nginx configuration file.', function() {
    var opts = { method: 'POST', body: JSON.stringify({ filename: filename }) };
    apiFetch('/api/sites/delete', opts).then(function(data) {
      if (data) {
        if (data.success) {
          toast(data.output || 'Site deleted', 'success');
          loadSites();
          setTimeout(refreshStatus, 500);
        } else {
          toast(data.output || 'Failed to delete site', 'error');
        }
      }
    });
  });
}

// ─── Toggle Site ────────────────────────────────────────────────────────────
function toggleSite(filename) {
  var opts = { method: 'POST', body: JSON.stringify({ filename: filename }) };
  apiFetch('/api/sites/toggle', opts).then(function(data) {
    if (data) {
      if (data.success) {
        toast(data.output || 'Site toggled', 'success');
        loadSites();
        setTimeout(refreshStatus, 500);
      } else {
        toast(data.output || 'Failed to toggle site', 'error');
        // Reload to reset toggle state
        loadSites();
      }
    }
  });
}

// ─── Config Editor ──────────────────────────────────────────────────────────
function loadConfigs() {
  apiFetch('/api/config').then(function(data) {
    if (!data || !data.files) return;
    configFiles = data.files;
    var select = document.getElementById('config-file-select');
    select.innerHTML = '';
    var keys = Object.keys(configFiles).sort();
    for (var i = 0; i < keys.length; i++) {
      var opt = document.createElement('option');
      opt.value = keys[i];
      opt.textContent = keys[i];
      select.appendChild(opt);
    }
    loadConfigFile();
  });
}

function loadConfigFile() {
  var select = document.getElementById('config-file-select');
  var filename = select.value;
  var editor = document.getElementById('config-editor');
  editor.value = configFiles[filename] || '';
}

function saveConfig() {
  var filename = document.getElementById('config-file-select').value;
  var content = document.getElementById('config-editor').value;
  var saveNfs = document.getElementById('config-save-nfs').checked;
  var out = document.getElementById('config-output');
  out.textContent = 'Saving...';
  apiPost('/api/config/save', {
    filename: filename, content: content, save_to_nfs: saveNfs
  }).then(function(data) {
    if (data) out.textContent = data.output || '';
  });
}

// Handle Tab key in editor
document.getElementById('config-editor').addEventListener('keydown', function(e) {
  if (e.key === 'Tab') {
    e.preventDefault();
    var ta = e.target;
    var start = ta.selectionStart;
    ta.value = ta.value.substring(0, start) + '    ' + ta.value.substring(ta.selectionEnd);
    ta.selectionStart = ta.selectionEnd = start + 4;
  }
});

// ─── Config Source ──────────────────────────────────────────────────────────
function toggleConfigSource() {
  var proto = document.getElementById('cs-protocol').value;
  document.querySelectorAll('.cs-fields').forEach(function(el) { el.style.display = 'none'; });
  var target = document.getElementById('cs-' + proto);
  if (target) target.style.display = '';
}

function loadConfigSource() {
  apiFetch('/api/config-source').then(function(data) {
    if (!data) return;
    var proto = data.protocol || 'nfs';
    document.getElementById('cs-protocol').value = proto;
    toggleConfigSource();
    // NFS fields
    document.getElementById('cs-nfs-server').value = data.nfs_server || '';
    document.getElementById('cs-nfs-path').value = data.nfs_path || '';
    // HTTPS fields
    document.getElementById('cs-https-url').value = data.https_url || '';
    document.getElementById('cs-https-auth').value = data.https_auth || '';
    document.getElementById('cs-https-verify').value = data.https_verify || 'yes';
    // S3 fields
    document.getElementById('cs-s3-bucket').value = data.s3_bucket || '';
    document.getElementById('cs-s3-prefix').value = data.s3_prefix || '';
    document.getElementById('cs-s3-region').value = data.s3_region || 'us-east-1';
    document.getElementById('cs-s3-key').value = data.s3_key || '';
    if (data.s3_secret) document.getElementById('cs-s3-secret').placeholder = '(set - enter new to change)';
    document.getElementById('cs-s3-endpoint').value = data.s3_endpoint || '';
  });
}

function saveConfigSource() {
  var proto = document.getElementById('cs-protocol').value;
  var out = document.getElementById('cs-output');
  var payload = { protocol: proto };

  if (proto === 'nfs') {
    payload.nfs_server = document.getElementById('cs-nfs-server').value;
    payload.nfs_path = document.getElementById('cs-nfs-path').value;
  } else if (proto === 'https') {
    payload.https_url = document.getElementById('cs-https-url').value;
    payload.https_auth = document.getElementById('cs-https-auth').value;
    payload.https_verify = document.getElementById('cs-https-verify').value;
  } else if (proto === 's3') {
    payload.s3_bucket = document.getElementById('cs-s3-bucket').value;
    payload.s3_prefix = document.getElementById('cs-s3-prefix').value;
    payload.s3_region = document.getElementById('cs-s3-region').value;
    payload.s3_key = document.getElementById('cs-s3-key').value;
    payload.s3_secret = document.getElementById('cs-s3-secret').value;
    payload.s3_endpoint = document.getElementById('cs-s3-endpoint').value;
  }

  apiPost('/api/config-source/settings', payload).then(function(data) {
    if (data) out.textContent = data.output || '';
  });
}

function testConfigSource() {
  var out = document.getElementById('cs-output');
  out.textContent = 'Testing connection...';
  var proto = document.getElementById('cs-protocol').value;
  var payload = { protocol: proto };

  if (proto === 'nfs') {
    payload.nfs_server = document.getElementById('cs-nfs-server').value;
    payload.nfs_path = document.getElementById('cs-nfs-path').value;
  } else if (proto === 'https') {
    payload.https_url = document.getElementById('cs-https-url').value;
    payload.https_auth = document.getElementById('cs-https-auth').value;
    payload.https_verify = document.getElementById('cs-https-verify').value;
  } else if (proto === 's3') {
    payload.s3_bucket = document.getElementById('cs-s3-bucket').value;
    payload.s3_prefix = document.getElementById('cs-s3-prefix').value;
    payload.s3_region = document.getElementById('cs-s3-region').value;
    payload.s3_key = document.getElementById('cs-s3-key').value;
    payload.s3_secret = document.getElementById('cs-s3-secret').value;
    payload.s3_endpoint = document.getElementById('cs-s3-endpoint').value;
  }

  apiPost('/api/config-source/test', payload).then(function(data) {
    if (data) out.textContent = data.output || '';
  });
}

function pullConfigNow() {
  var out = document.getElementById('cs-output');
  out.textContent = 'Pulling config...';
  apiPost('/api/config-source/pull').then(function(data) {
    if (data) out.textContent = data.output || '';
  });
}

// ─── Logging ────────────────────────────────────────────────────────────────
function switchLogMode(mode) {
  document.querySelectorAll('[data-logmode]').forEach(function(btn) {
    btn.classList.toggle('active', btn.dataset.logmode === mode);
  });
  document.getElementById('logging-syslog-fields').style.display = mode === 'syslog' ? '' : 'none';
}

function getSelectedLogMode() {
  var active = document.querySelector('[data-logmode].active');
  return active ? active.dataset.logmode : 'file';
}

function loadLogging() {
  apiFetch('/api/logging').then(function(data) {
    if (!data) return;
    switchLogMode(data.log_mode || 'file');
    document.getElementById('log-syslog-server').value = data.syslog_server || '';
    document.getElementById('log-syslog-port').value = data.syslog_port || '514';
    document.getElementById('log-syslog-tag').value = data.syslog_tag || '419proxy';
  });
}

function saveLogging() {
  var mode = getSelectedLogMode();
  var out = document.getElementById('logging-output');
  var payload = {
    log_mode: mode,
    syslog_server: document.getElementById('log-syslog-server').value,
    syslog_port: document.getElementById('log-syslog-port').value,
    syslog_tag: document.getElementById('log-syslog-tag').value
  };
  out.textContent = 'Saving...';
  apiPost('/api/logging/settings', payload).then(function(data) {
    if (data) out.textContent = data.output || '';
  });
}

// ─── ACME Renewal Daemon ────────────────────────────────────────────────────
function loadAcmeRenewStatus() {
  apiFetch('/api/acme/renew-status').then(function(data) {
    if (!data) return;
    var badge = document.getElementById('acme-renew-badge');
    var info = document.getElementById('acme-renew-info');
    if (badge) {
      badge.textContent = data.running ? 'Running' : 'Stopped';
      badge.className = 'badge ' + (data.running ? 'running' : 'stopped');
    }
    if (info) {
      if (data.running) {
        info.textContent = 'PID: ' + (data.pid || '--') + ' | Checks every 12 hours';
      } else if (!data.acme_installed) {
        info.textContent = 'acme.sh not installed';
      } else {
        info.textContent = 'Daemon is not running';
      }
    }
  });
}

function toggleAcmeRenew(action) {
  apiPost('/api/acme/renew-toggle', { action: action }).then(function() {
    setTimeout(loadAcmeRenewStatus, 500);
  });
}

// ─── SSL Certificates ──────────────────────────────────────────────────────
function loadSSL() {
  apiFetch('/api/ssl').then(function(data) {
    if (!data) return;
    var grid = document.getElementById('ssl-list');
    grid.innerHTML = '';
    if (!data.certs || data.certs.length === 0) {
      grid.innerHTML = '<p style="color:var(--text-dim)">No certificates installed</p>';
      return;
    }
    for (var i = 0; i < data.certs.length; i++) {
      var cert = data.certs[i];
      var card = document.createElement('div');
      card.className = 'ssl-card';
      card.innerHTML =
        '<div class="cert-name">' + esc(cert.file) + '</div>' +
        '<div class="cert-detail">Subject: ' + esc(cert.subject || '--') + '</div>' +
        '<div class="cert-detail">Expires: ' + esc(cert.expires || '--') + '</div>' +
        '<div class="cert-detail">Issuer: ' + esc(cert.issuer || '--') + '</div>';
      grid.appendChild(card);
    }
  });
}

function uploadCert() {
  var name = document.getElementById('ssl-name').value.trim();
  var cert = document.getElementById('ssl-cert').value;
  var key = document.getElementById('ssl-key').value;
  var saveNfs = document.getElementById('ssl-save-nfs').checked;
  var out = document.getElementById('ssl-output');
  if (!name || !cert || !key) {
    toast('Name, certificate, and key are required', 'error');
    return;
  }
  out.textContent = 'Uploading...';
  apiPost('/api/ssl/upload', { name: name, cert: cert, key: key, save_to_nfs: saveNfs }).then(function(data) {
    if (data) {
      out.textContent = data.output || '';
      loadSSL();
    }
  });
}

// ─── ACME / Let's Encrypt ────────────────────────────────────────────────────
function loadAcmeSettings() {
  apiFetch('/api/acme/settings').then(function(data) {
    if (!data) return;
    var status = document.getElementById('acme-status-text');
    if (data.installed) {
      status.textContent = 'acme.sh is installed';
      status.style.color = 'var(--green)';
    } else {
      status.textContent = 'acme.sh is not installed - install it via SSH: curl https://get.acme.sh | sh';
      status.style.color = 'var(--yellow)';
    }
    if (data.email) document.getElementById('acme-email').value = data.email;
    if (data.cf_email) document.getElementById('acme-cf-email').value = data.cf_email;
    if (data.cf_token_set) document.getElementById('acme-cf-token').placeholder = '(token is set - enter new to change)';
    if (data.cf_key_set) document.getElementById('acme-cf-key').placeholder = '(key is set - enter new to change)';
  });
}

function saveAcmeSettings() {
  var payload = {
    email: document.getElementById('acme-email').value.trim(),
    cf_token: document.getElementById('acme-cf-token').value.trim(),
    cf_email: document.getElementById('acme-cf-email').value.trim(),
    cf_key: document.getElementById('acme-cf-key').value.trim()
  };
  apiPost('/api/acme/settings', payload);
}

function issueAcmeCert() {
  var domains = document.getElementById('acme-domains').value.trim();
  if (!domains) {
    toast('Enter at least one domain', 'error');
    return;
  }
  var out = document.getElementById('acme-output');
  out.textContent = 'Requesting certificate... This may take 1-2 minutes for DNS propagation.';
  var opts = { method: 'POST', body: JSON.stringify({ domains: domains.split(/\s+/) }) };
  apiFetch('/api/acme/issue', opts).then(function(data) {
    if (data) {
      out.textContent = data.output || '';
      if (data.success) {
        toast('Certificate issued successfully', 'success');
        loadSSL();
      } else {
        toast('Certificate request failed', 'error');
      }
    }
  });
}

function renewAcmeCerts() {
  var out = document.getElementById('acme-output');
  out.textContent = 'Renewing all certificates...';
  apiPost('/api/acme/renew').then(function(data) {
    if (data) {
      out.textContent = data.output || '';
      loadSSL();
    }
  });
}

// ─── Network ────────────────────────────────────────────────────────────────
function loadNetwork() {
  apiFetch('/api/network').then(function(data) {
    if (!data) return;
    var box = document.getElementById('net-info');
    var html = '<table>';
    if (data.interfaces) {
      for (var i = 0; i < data.interfaces.length; i++) {
        var iface = data.interfaces[i];
        html += '<tr><td>' + esc(iface.interface) + '</td><td>' + esc(iface.address) + '</td></tr>';
      }
    }
    html += '<tr><td>Gateway</td><td>' + esc(data.gateway || '--') + '</td></tr>';
    html += '<tr><td>DNS</td><td>' + esc((data.dns || []).join(', ') || '--') + '</td></tr>';
    html += '</table>';
    box.innerHTML = html;
  });
}

function saveNetwork() {
  apiPost('/api/network/config', {
    interface: document.getElementById('net-iface').value,
    ip: document.getElementById('net-ip').value,
    netmask: document.getElementById('net-mask').value,
    gateway: document.getElementById('net-gw').value,
    dns: document.getElementById('net-dns').value,
  }).then(function(data) {
    var out = document.getElementById('net-output');
    if (data) out.textContent = data.output || '';
  });
}

// ─── Logs ───────────────────────────────────────────────────────────────────
function loadLogs() {
  var type = document.getElementById('log-type').value;
  var lines = document.getElementById('log-lines').value;
  apiFetch('/api/logs?type=' + type + '&lines=' + lines).then(function(data) {
    if (data) {
      var el = document.getElementById('log-content');
      el.textContent = data.content || 'No logs available';
      el.scrollTop = el.scrollHeight;
    }
  });
}

function toggleAutoLog() {
  if (document.getElementById('log-auto').checked) {
    logInterval = setInterval(loadLogs, 3000);
  } else {
    clearInterval(logInterval);
  }
}

// ─── Utility ────────────────────────────────────────────────────────────────
function esc(s) {
  if (s === null || s === undefined) return '';
  var d = document.createElement('div');
  d.textContent = String(s);
  return d.innerHTML;
}

// ─── Init ───────────────────────────────────────────────────────────────────
refreshStatus();
refreshInterval = setInterval(refreshStatus, 10000);

// Try to load sites data in the background for dashboard overview
apiFetch('/api/sites').then(function(data) {
  if (data) {
    sitesData = data;
    updateDashboardSitesOverview(data);
  }
});
