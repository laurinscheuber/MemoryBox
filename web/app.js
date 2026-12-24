(() => {
  const REPO = 'laurinscheuber/MemoryBox';
  const RELEASES_API = `https://api.github.com/repos/${REPO}/releases?per_page=6`;

  const formatBytes = (bytes, extLabel) => {
    if (!Number.isFinite(bytes) || bytes <= 0) return '';
    const mb = bytes / (1024 * 1024);
    if (mb >= 1) return `${mb.toFixed(1)} MB (${extLabel})`;
    return `${Math.round(bytes / 1024)} KB (${extLabel})`;
  };

  const formatDate = (iso) => {
    if (!iso) return '';
    try {
      return new Intl.DateTimeFormat('de-CH', {
        day: 'numeric',
        month: 'long',
        year: 'numeric'
      }).format(new Date(iso));
    } catch {
      return '';
    }
  };

  // 1. Live GitHub Releases Hydration (prefers .dmg installer, falls back to .zip)
  async function loadLatestReleases() {
    try {
      const response = await fetch(RELEASES_API, {
        headers: { Accept: 'application/vnd.github+json' }
      });
      if (!response.ok) return;

      const releases = await response.json();
      if (!Array.isArray(releases) || releases.length === 0) return;

      const latest = releases.find((r) => !r.draft && !r.prerelease) || releases[0];
      const assets = latest.assets || [];
      const dmgAsset = assets.find(
        (a) => a.name.startsWith('MemoryBox-') && a.name.toLowerCase().endsWith('.dmg')
      );
      const zipAsset = assets.find(
        (a) => a.name.startsWith('MemoryBox-') && a.name.toLowerCase().endsWith('.zip')
      );
      const primaryAsset = dmgAsset || zipAsset;

      if (latest.tag_name) {
        document.querySelectorAll('[data-version-label]').forEach((el) => {
          el.textContent = latest.tag_name;
        });
      }

      if (primaryAsset) {
        const extLabel = primaryAsset.name.toLowerCase().endsWith('.dmg') ? 'DMG' : 'ZIP';
        document.querySelectorAll('[data-download-link]').forEach((link) => {
          link.setAttribute('href', primaryAsset.browser_download_url);
        });
        document.querySelectorAll('[data-installer-name]').forEach((el) => {
          el.textContent = primaryAsset.name;
        });
        const formattedSize = formatBytes(primaryAsset.size, extLabel);
        if (formattedSize) {
          document.querySelectorAll('[data-release-size]').forEach((el) => {
            el.textContent = formattedSize;
          });
        }
      }

      const publishedLabel = document.querySelector('[data-release-published]');
      if (publishedLabel && latest.published_at) {
        publishedLabel.textContent = `${latest.name || latest.tag_name} · Veröffentlicht am ${formatDate(latest.published_at)}`;
      }

      renderChangelog(releases.filter((r) => !r.draft));
    } catch {
      // Static fallback links remain active offline or if GitHub rate-limits
    }
  }

  function renderChangelog(releases) {
    const container = document.getElementById('changelog-content');
    if (!container) return;
    container.textContent = '';

    releases.forEach((rel) => {
      const article = document.createElement('article');
      article.className = 'release-entry';

      const head = document.createElement('div');
      head.className = 'release-entry-head';

      const title = document.createElement('strong');
      title.textContent = rel.name || rel.tag_name;

      const date = document.createElement('span');
      date.className = 'release-entry-date';
      date.textContent = formatDate(rel.published_at);

      head.append(title, date);
      article.appendChild(head);

      const notes = document.createElement('p');
      notes.className = 'release-entry-notes';
      const cleaned = (rel.body || 'Keine Beschreibung hinterlegt.').trim();
      notes.textContent = cleaned;
      article.appendChild(notes);

      container.appendChild(article);
    });
  }

  // 2. Interactive Preview Tabs (Accessible keyboard + click support)
  const tabs = Array.from(document.querySelectorAll('[role="tab"]'));
  tabs.forEach((tab) => {
    tab.addEventListener('click', () => activateTab(tab));
    tab.addEventListener('keydown', (event) => {
      const currentIdx = tabs.indexOf(tab);
      if (event.key === 'ArrowRight') {
        event.preventDefault();
        const next = tabs[(currentIdx + 1) % tabs.length];
        next.focus();
        activateTab(next);
      } else if (event.key === 'ArrowLeft') {
        event.preventDefault();
        const prev = tabs[(currentIdx - 1 + tabs.length) % tabs.length];
        prev.focus();
        activateTab(prev);
      }
    });
  });

  function activateTab(selectedTab) {
    tabs.forEach((tab) => {
      const active = tab === selectedTab;
      tab.setAttribute('aria-selected', String(active));
      const panelId = tab.getAttribute('aria-controls');
      const panel = panelId ? document.getElementById(panelId) : null;
      if (panel) {
        panel.hidden = !active;
      }
    });
  }

  // 3. Native Changelog Dialog with light-dismiss fallback
  const dialog = document.getElementById('changelog-dialog');
  const openTriggers = [
    document.getElementById('open-changelog-btn'),
    document.getElementById('footer-changelog-btn')
  ].filter(Boolean);

  openTriggers.forEach((btn) => {
    btn.addEventListener('click', () => {
      if (dialog && typeof dialog.showModal === 'function') {
        dialog.showModal();
      }
    });
  });

  if (dialog) {
    dialog.addEventListener('click', (event) => {
      if (event.target === dialog) {
        dialog.close();
      }
    });
  }

  // 4. Copy-to-Clipboard for Terminal command
  document.querySelectorAll('[data-copy-target]').forEach((btn) => {
    btn.addEventListener('click', async () => {
      const targetId = btn.getAttribute('data-copy-target');
      const codeEl = targetId ? document.getElementById(targetId) : null;
      if (!codeEl) return;

      try {
        await navigator.clipboard.writeText(codeEl.textContent || '');
        const original = btn.textContent;
        btn.textContent = 'Kopiert ✓';
        window.setTimeout(() => {
          btn.textContent = original;
        }, 1800);
      } catch {
        // Ignore clipboard denial cleanly
      }
    });
  });

  loadLatestReleases();
})();
