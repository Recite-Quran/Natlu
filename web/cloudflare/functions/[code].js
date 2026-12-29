export async function onRequest(context) {
  const { params, next } = context;
  const rawCode = (params.code || '').trim();

  // Strictly match 5-digit room codes.
  // Any other path (e.g. sw.js, manifest.json, favicon.png, badges/*) passes through to static assets.
  if (!/^\d{5}$/.test(rawCode)) {
    return next();
  }

  const code = rawCode;
  const title = `دعوة لتلاوة القرآن معاً • ${code}`;
  const desc = 'اضغط للانضمام: واحد يتلو والجميع يتابع في المصحف. Tap to join and recite the Quran together.';
  const appSchemeUrl = `natlu://maglis/${code}`;
  const playStoreUrl = 'https://play.google.com/store/apps/details?id=com.recitequran.app';
  const appStoreUrl = 'https://apps.apple.com/app/id6806614841';
  const webAppUrl = `/#/${code}`;
  
  // Telegram-style Android Intent URI: forces native app launch or falls back to Play Store
  const androidIntentUrl = `intent://maglis/${code}#Intent;scheme=natlu;package=com.recitequran.app;S.browser_fallback_url=https%3A%2F%2Fplay.google.com%2Fstore%2Fapps%2Fdetails%3Fid%3Dcom.recitequran.app;end`;

  const html = `<!DOCTYPE html>
<html lang="ar" dir="rtl">
<head>
  <meta charset="UTF-8">
  <meta name="viewport" content="width=device-width, initial-scale=1.0">
  <meta name="theme-color" media="(prefers-color-scheme: light)" content="#F3F0E9">
  <meta name="theme-color" media="(prefers-color-scheme: dark)" content="#191815">
  <title>${title}</title>
  
  <!-- Open Graph / WhatsApp / Telegram Preview Cards (1200x630) -->
  <meta property="og:type" content="website">
  <meta property="og:site_name" content="اتلو القران — Recite Quran">
  <meta property="og:title" content="${title}">
  <meta property="og:description" content="${desc}">
  <meta property="og:image" content="https://natlu.pages.dev/meeting-preview.png">
  <meta property="og:image:secure_url" content="https://natlu.pages.dev/meeting-preview.png">
  <meta property="og:image:type" content="image/png">
  <meta property="og:image:width" content="1200">
  <meta property="og:image:height" content="630">
  <meta property="og:image:alt" content="نتلو القرآن معاً — Join us to recite the Quran together">
  <meta property="og:url" content="https://natlu.pages.dev/${code}">
  <meta name="twitter:card" content="summary_large_image">
  <meta name="twitter:title" content="${title}">
  <meta name="twitter:description" content="${desc}">
  <meta name="twitter:image" content="https://natlu.pages.dev/meeting-preview.png">
  <link rel="image_src" href="https://natlu.pages.dev/meeting-preview.png">

  <!-- Favicons -->
  <link rel="icon" type="image/png" sizes="192x192" href="/icons/Icon-192.png">
  <link rel="icon" type="image/png" href="/icons/favicon.png">
  <link rel="shortcut icon" href="/icons/favicon.png">
  <link rel="apple-touch-icon" href="/icons/apple-touch-icon.png">

  <link rel="preconnect" href="https://fonts.googleapis.com">
  <link rel="preconnect" href="https://fonts.gstatic.com" crossorigin>
  <link href="https://fonts.googleapis.com/css2?family=Onest:wght@100..900&family=Vazirmatn:wght@100..900&display=swap" rel="stylesheet">

  <style>
    /* The app's own colours: _whiteColors and _blackColors in lib/core/app_state.dart. */
    :root {
      color-scheme: light dark;
      --bg: #F3F0E9;
      --surface: #FBF8F3;
      --surface-high: #EBE7DE;
      --border: #DAD4C8;
      --primary: #29596D;
      --on-primary: #FFFFFF;
      --text: #322D28;
      --text-secondary: #554E48;
      --muted: #686058;
      --hero: #29596D;
      --on-hero: #FFFFFF;
      --on-hero-soft: #D5E3E9;
      --hero-inset: #1F4A5C;
    }

    @media (prefers-color-scheme: dark) {
      :root {
        --bg: #191815;
        --surface: #201E1C;
        --surface-high: #282522;
        --border: #3B3833;
        --primary: #80A9B9;
        --on-primary: #10252D;
        --text: #D3CFC5;
        --text-secondary: #B5B0A8;
        --muted: #9B968E;
        --hero: #20363F;
        --on-hero: #E3DFD5;
        --on-hero-soft: #A9C3CD;
        --hero-inset: #182A31;
      }
    }

    * { box-sizing: border-box; margin: 0; padding: 0; -webkit-tap-highlight-color: transparent; }

    body {
      min-height: 100vh;
      min-height: 100dvh;
      display: flex;
      padding: 24px 16px;
      background: var(--bg);
      color: var(--text);
      font-family: "Onest", "Vazirmatn", system-ui, sans-serif;
      text-align: center;
    }

    /* Auto margins centre it, and never cut its top on a short screen. */
    main { width: 100%; max-width: 380px; margin: auto; }

    .ayah-text {
      font-size: 13.5px;
      font-weight: 600;
      color: var(--muted);
      line-height: 1.5;
      margin-bottom: 20px;
      letter-spacing: 0.1px;
    }

    /* The invitation: who, what, and the code, in one calm block of the app's blue. */
    .invite {
      background: var(--hero);
      color: var(--on-hero);
      border-radius: 32px;
      padding: 28px 12px 12px;
    }
    .brand { display: inline-flex; align-items: center; gap: 10px; font-size: 14px; font-weight: 500; color: var(--on-hero-soft); }
    .app-icon { width: 36px; height: 36px; border-radius: 10px; }
    h1 { margin: 20px 0 28px; font-size: 30px; font-weight: 700; line-height: 1.45; text-wrap: balance; }

    button, .btn { font: inherit; cursor: pointer; }
    :focus-visible { outline: 2px solid var(--primary); outline-offset: 3px; }

    .code {
      display: block;
      width: 100%;
      padding: 18px 12px 14px;
      background: var(--hero-inset);
      color: var(--on-hero);
      border: 0;
      border-radius: 22px;
    }
    .code:focus-visible { outline-color: var(--on-hero); outline-offset: -5px; }
    .code-digits {
      display: block;
      direction: ltr;
      font-size: 46px;
      font-weight: 600;
      line-height: 1.2;
      letter-spacing: 10px;
      padding-left: 10px; /* balances the space after the last digit */
      font-variant-numeric: tabular-nums;
    }
    .code-hint { display: block; margin-top: 4px; font-size: 13px; line-height: 1.6; color: var(--on-hero-soft); }

    .actions { margin-top: 16px; }
    .btn {
      display: flex;
      align-items: center;
      justify-content: center;
      width: 100%;
      min-height: 58px;
      background: var(--surface-high);
      border-radius: 29px;
      color: var(--text);
      font-size: 16px;
      font-weight: 600;
      text-decoration: none;
    }
    .btn + .btn { margin-top: 10px; }
    .btn-primary { background: var(--primary); color: var(--on-primary); }
    .btn:active, .code:active { opacity: 0.8; }

    .no-app { margin-top: 14px; font-size: 14px; line-height: 1.7; color: var(--text-secondary); }

    /* Google Play stays on the left, App Store on the right. */
    .stores { display: flex; justify-content: center; gap: 12px; margin-top: 28px; direction: ltr; }
    .stores a { border-radius: 8px; }
    .stores img { display: block; height: 40px; width: auto; max-width: 100%; }
  </style>
</head>
<body>
  <main>
    <div class="ayah-text">و ما اسالكم عليه من اجر ان اجري الا على رب العالمين</div>

    <div class="invite">
      <div class="brand">
        <img src="/icons/app_icon.png" alt="" class="app-icon">
        <span>اتلو القران • <bdi lang="en">Recite Quran</bdi></span>
      </div>
      <h1>مجلس تلاوة القرآن العظيم</h1>

      <button type="button" class="code" id="copy" aria-label="نسخ رمز المجلس ${code}">
        <span class="code-digits">${code}</span>
        <span class="code-hint" id="hint" role="status">المس للنسخ • Tap to copy</span>
      </button>
    </div>

    <div class="actions">
      <a href="${appSchemeUrl}" class="btn btn-primary" id="open">فتح في التطبيق</a>
      <a href="${webAppUrl}" class="btn">المتابعة عبر الويب</a>
      <p class="no-app" id="no-app" role="status" hidden>لم يفتح التطبيق؟ ثبّته من المتجر، أو تابع عبر الويب.</p>
    </div>

    <div class="stores">
      <a href="${playStoreUrl}" target="_blank" rel="noopener"><img src="/badges/google_play.svg" alt="Google Play"></a>
      <a href="${appStoreUrl}" target="_blank" rel="noopener"><img src="/badges/app_store.svg" alt="App Store"></a>
    </div>
  </main>

  <script>
    const openLink = document.getElementById('open');
    const noApp = document.getElementById('no-app');
    const hint = document.getElementById('hint');
    const hintText = hint.textContent;
    let hintTimer;

    // Android goes to Play by itself when the app is missing.
    if (/android/i.test(navigator.userAgent)) openLink.href = "${androidIntentUrl}";

    // Elsewhere a missing app fails silently, so say what to do next.
    openLink.addEventListener('click', () => {
      setTimeout(() => {
        if (!document.hidden && document.hasFocus()) noApp.hidden = false;
      }, 2000);
    });

    function copyOldWay(text) {
      const box = document.createElement('textarea');
      box.value = text;
      box.readOnly = true;
      box.style.cssText = 'position:fixed;top:0;opacity:0;font-size:16px';
      document.body.appendChild(box);
      box.select();
      box.setSelectionRange(0, text.length);
      let copied = false;
      try { copied = document.execCommand('copy'); } catch (_) {}
      box.remove();
      return copied;
    }

    document.getElementById('copy').addEventListener('click', async () => {
      let copied = false;
      try {
        await navigator.clipboard.writeText("${code}");
        copied = true;
      } catch (_) {
        copied = copyOldWay("${code}");
      }
      hint.textContent = copied ? 'تم النسخ • Copied' : 'تعذر النسخ • Could not copy';
      clearTimeout(hintTimer);
      hintTimer = setTimeout(() => { hint.textContent = hintText; }, 2000);
    });
  </script>
</body>
</html>`;

  return new Response(html, {
    headers: {
      'Content-Type': 'text/html; charset=utf-8',
      'Cache-Control': 'public, max-age=60',
    },
  });
}
