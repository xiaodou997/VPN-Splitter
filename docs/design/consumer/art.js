// Original vector artwork for the offline design. No site favicons, fonts or app inventory are requested.
const glyphs = {
  plus: 'M5 12h14M12 5v14',
  close: 'M6 6l12 12M18 6 6 18',
  down: 'm6 9 6 6 6-6',
  updown: 'm8 8 4-4 4 4m-8 8 4 4 4-4',
  next: 'm9 5 7 7-7 7',
  back: 'm15 5-7 7 7 7',
  check: 'm4 12 5 5L20 6',
  minus: 'M5 12h14',
  layers: 'm12 2 10 5.5L12 13 2 7.5Z M2 12l10 5.5L22 12M2 16.5 12 22l10-5.5',
  more: 'M4 12h.2m7.7 0h.2m7.7 0h.2',
  search: 'M18 10.4a7.6 7.6 0 1 1-15.2 0 7.6 7.6 0 1 1 15.2 0ZM16 16l5.1 5.1',
  globe: 'M22 12a10 10 0 1 1-20 0 10 10 0 1 1 20 0ZM2 12h20M12 2c-5.6 5-5.6 15 0 20 5.6-5 5.6-15 0-20Z',
  apps: 'M3 3h7v7H3zM14 14h7v7h-7zM3 14h7v7H3zM14 3h7v7h-7z',
  shield:
    'M12 2C9 4 6 5 3.8 5.4c0 8.3.7 12.3 8.2 16.6 7.5-4.3 8.2-8.3 8.2-16.6C18 5 15 4 12 2Z M8.5 12l2.3 2.3 5-5',
  split: 'M12 21v-4c0-6-8-6-8-13m0 5V4h5m3 13c0-6 8-6 8-13m-5 0h5v5',
  power: 'M12 2v9.2M6.4 5.3a9 9 0 1 0 11.2 0',
  help: 'M22 12a10 10 0 1 1-20 0 10 10 0 1 1 20 0ZM9 9a3.1 3.1 0 1 1 5 2.4c-1.6 1.2-2 1.3-2 2.9M12 17.6v.1',
  info: 'M22 12a10 10 0 1 1-20 0 10 10 0 1 1 20 0ZM12 11v5m0-9v.4',
  warn: 'M10.2 4.3a2.1 2.1 0 0 1 3.6 0l8.3 14.1a1.8 1.8 0 0 1-1.6 2.7h-17a1.8 1.8 0 0 1-1.6-2.7ZM12 9.1v4.6m0 3.3v.1',
  done: 'M22 12a10 10 0 1 1-20 0 10 10 0 1 1 20 0ZM7.5 12l3.2 3.2 5.8-6',
  gear: 'M10 2h4l.6 2.6 2.2.9 2.2-1.4 2.7 2.9-1.3 2.2.9 2.1 2.2.4v3.8l-2.4.6-.9 2 1.1 2.3-2.8 2.7-2.2-1.4-2 .8-.6 2.4h-3.9L9 22.5l-2-.8-2.2 1.4-2.8-2.8 1.3-2.2-.8-2.1-2.5-.5v-3.8l2.6-.7.8-2-1.3-2.2L5 4.1l2.1 1.4 2.2-.9ZM16 13.5a4.1 4.1 0 1 1-8.2 0 4.1 4.1 0 1 1 8.2 0Z',
  refresh: 'M21 11A9 9 0 1 0 18.5 18.5M21 4v7h-7',
  network: 'M8 3h8v6H8zM2 16h7v5H2zM15 16h7v5h-7zM12 9v4m-6 3v-3h12v3',
  server:
    'M5 3h14a2 2 0 0 1 2 2v5a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2ZM3 9v10a2 2 0 0 0 2 2h14a2 2 0 0 0 2-2v-9M7 7.5h1m-1 9h1',
  vpn: 'M8 7H6a5 5 0 1 0 0 10h2m8 0h2a5 5 0 1 0 0-10h-2M7 12h10',
  lock: 'M6 10h12a2 2 0 0 1 2 2v7a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2v-7a2 2 0 0 1 2-2Zm1.5 0V7a4.5 4.5 0 0 1 9 0v3M12 14v3',
  upload: 'M12 16V3m-5 5 5-5 5 5M4 14v5a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2v-5',
  download: 'M12 3v13m-5-5 5 5 5-5M4 14v5a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2v-5',
  doc: 'M6 2h8l5 5v13a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2ZM13 2v6h6m-11 5h7m-7 4h5',
  rule: 'M9 5h12M9 12h12M9 19h12M3 5h.9M3 12h.9M3 19h.9',
  sun: 'M17 12a5 5 0 1 1-10 0 5 5 0 1 1 10 0ZM12 1v2m0 18v2M1 12h2m18 0h2M4 4l1.6 1.6m12.8 12.8L20 20M4 20l1.6-1.6M18.4 5.6 20 4',
  moon: 'M21 14a9.7 9.7 0 0 1-11-11A9.7 9.7 0 1 0 21 14Z',
  monitor: 'M4 4h16q1 0 1 1v11q0 1-1 1H4q-1 0-1-1V5q0-1 1-1ZM12 17v4m-5 0h10',
  chart: 'M3 19v-6m6 6V5m6 14V9m6 10V3',
  pencil: 'M16 4l4 4M3 21l5.2-1 13-13a1.8 1.8 0 0 0 0-2.5L19.5 2.8a1.8 1.8 0 0 0-2.5 0l-13 13Z',
  trash: 'M3 6h18m-12 0V3h6v3m-10 0 1 15h12l1-15M10 10v7m4-7v7',
  copy: 'M8 8h13v13H8zM4 16H3V3h13v1',
  clock: 'M22 12a10 10 0 1 1-20 0 10 10 0 1 1 20 0ZM12 6v6l4 2',
  cloud: 'M7.1 19h11a4.8 4.8 0 0 0 .7-9.5A7 7 0 0 0 5.2 9a5.2 5.2 0 0 0 1.9 10Z',
  music:
    'M9 17V6l11-2v11M9 17c0 3.7-6.5 4.5-6.5 1.4S9 14.5 9 17Zm11-2c0 3.7-6.5 4.5-6.5 1.4s6.5-3.9 6.5-1.4Z',
  chat: 'M5 17a8 8 0 0 1-2.5-6C2.5 6.5 7 3 12 3s9.5 3.5 9.5 8S17 19 12 19q-1 0-2.5-.3L4 21Z M8 11h.2m3.7 0h.2m3.7 0h.2',
  play: 'M7 4.8v14.4l12-7.2Z',
  map: 'm2 6 6-3 8 3 6-3v15l-6 3-8-3-6 3ZM8 3v15m8-12v15',
  arrow: 'M3 12h18m-7-7 7 7-7 7',
  arrowup: 'M12 21V3m-7 7 7-7 7 7',
}
function icon(name, size = 18, weight = 1.8) {
  return `<svg width="${size}" height="${size}" viewBox="${name === 'gear' ? '-1 1 26 25' : '0 0 24 24'}" fill="none" stroke="currentColor" stroke-width="${name === 'more' ? 3.4 : weight}" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="${glyphs[name]}"/></svg>`
}
const owl = '<img class="owl" src="../../../assets/branding/mascot-owl.webp" alt="">'
function landscape(night, tall = false) {
  // The same valley extends into the taller onboarding panel.
  const scheme = night
    ? [
        '#25225d',
        '#433a86',
        '#965fa9',
        '#f9a495',
        '#af81c3',
        '#8964ac',
        '#654d9d',
        '#504691',
        '#394089',
        '#292c66',
        '#1d1f53',
        '#121332',
      ]
    : [
        '#b4b3fb',
        '#dad3ff',
        '#ffd9d2',
        '#fff3cc',
        '#e6bad7',
        '#c398d6',
        '#9a81d5',
        '#8068c2',
        '#6956b3',
        '#50409b',
        '#382e81',
        '#292262',
      ]
  const [top, mid, glow, light, peak, mauve, ridge, far, hill, wood, pine, deep] = scheme
  let seed = 31
  const rand = () => (seed = (seed * 16807) % 2147483647) / 2147483647
  const tree = (x, y, h, c) =>
    `<use href="#pine" fill="${c}" transform="translate(${x.toFixed(1)} ${y.toFixed(1)}) scale(${(h / 40).toFixed(2)})"/>`
  function forest(start, end, y1, y2, base, color, n) {
    let line = ''
    for (let i = 0; i < n; i++) {
      let t = i / n
      line += tree(
        start + (end - start) * t,
        y1 + (y2 - y1) * t + 2 * Math.sin(t * 18),
        base * (rand() * 0.82 + 0.28) * (1.25 - t),
        color,
      )
    }
    return line
  }
  const extra = tall ? 168 : 0
  const stars = Array.from(
    { length: night ? 72 : 16 },
    () =>
      `<circle cx="${(rand() * 330).toFixed(1)}" cy="${(rand() * (125 + extra)).toFixed(1)}" r="${(0.3 + rand() * 0.8).toFixed(2)}"/>`,
  ).join('')
  return `<svg class="land" viewBox="0 0 330 ${262 + extra}" preserveAspectRatio="none" aria-hidden="true">
  <defs>
    <linearGradient id="sky" x2=".24" y2="1"><stop stop-color="${top}"/><stop offset=".46" stop-color="${mid}"/><stop offset=".72" stop-color="${glow}"/><stop offset="1" stop-color="${light}"/></linearGradient>
    <radialGradient id="sun"><stop stop-color="${light}"/><stop offset="1" stop-color="${glow}" stop-opacity="0"/></radialGradient>
    <linearGradient id="lake" x2=".24" y2="1"><stop stop-color="${glow}"/><stop offset=".29" stop-color="${ridge}"/><stop offset="1" stop-color="${wood}"/></linearGradient>
    <path id="pine" d="M0-40 -4-28 -2-29 -6-21 -3-22 -8-13 -4-15 -10-4 -1-6 -1 2 1 2 1-6 9-4 4-14 8-13 3-22 6-21 2-29 4-28Z"/>
  </defs>
  <path fill="url(#sky)" d="M0 0H330V${262 + extra}H0Z"/>
  <g fill="white" opacity=".76">${stars}</g>
  <g transform="translate(0 ${extra})">
  <circle fill="url(#sun)" cx="235" cy="138" r="112"/>
  <circle fill="#fffbe9" cx="235" cy="138" r="22"/>
  <g fill="white" opacity="${night ? 0.15 : 0.48}">
    <path d="M0 119h86l-19-3H53l-5-3-18-1-10-4H0zM245 100h85V86l-13 2-11 5h-23l-11 4zM88 138h80l-19-3h-23l-10-2zM217 156h64l-27-2h-20z"/>
  </g>
  <path d="M0 122l27 17 20-6 26 23 18-4 16 6 32-17 16 8 9-3 23 12 35-7 11 6 35-21 19 9 43-28v100H0Z" fill="${peak}"/>
  <path d="M0 109l23 14 11-2 20 15 11-5 24 21 12-3 27 16 17-9 8 4 21-8 15 12 18 7 33-11 44-35 10 4 22-18 14 9v98H0Z" fill="${mauve}"/>
  <path d="M0 109l23 14 11-2 20 15-21-8-6 5-14-8L0 124ZM240 160l44-35 10 4 22-18-10 15-15 10-4-3-10 8-7-1z" fill="${glow}" opacity=".68"/>
  <path d="M0 128l12 4 12 12 35 3 17 11 23 5 27 12 17-3 28 10 24-5 11 4 45-9 39-23 10 3 30-19v96H0Z" fill="${ridge}"/>
  <path d="M0 145q29 5 51 19l35 7 26 13 30 2 26 7 41-8 15 2 47-19 34-8 25-13v77H0Z" fill="${far}"/>
  <path d="M0 159q19 5 46 19t57 14l43 10 39-1 28-6 31 1 53-22 33-6v52H0Z" fill="${hill}"/>
  <path fill="url(#lake)" d="M0 201H330V262H0Z"/>
  <path fill="${glow}" opacity=".65" d="M67 207h173l-62 1zm133 6h59l-30 1zm-18 5h38l-25 1zm-120 3h82l-39 1z"/>
  <path d="M0 175l32 11 45 15 62 9H0ZM330 177l-50 17-33 5-31 7h114Z" fill="${wood}"/>
  ${forest(0, 112, 179, 208, 15, wood, 68)}${forest(330, 234, 178, 203, 17, wood, 62)}
  <path fill="${pine}" d="M0 181l41 19 23 12 42 10 26 10H0ZM330 195l-43 14-23 5-27 5-29 5h122Z"/>
  ${forest(0, 104, 186, 224, 29, pine, 46)}${forest(330, 230, 196, 222, 32, pine, 45)}
  <path fill="${deep}" d="M0 212l76 18 77 28 85-14 92-33v53H0Z"/>
  ${forest(0, 135, 217, 255, 52, deep, 52)}${forest(330, 202, 218, 255, 57, deep, 46)}
  <g stroke="${wood}" stroke-width="1.45" stroke-linecap="round" fill="none"><path d="M96 111q4 0 6 3 2-4 6-5m6-5q3-.3 4 2 2-3 5-3m-57 3q2 0 4 2 1-2 4-3"/></g>
  ${
    tall
      ? ''
      : `<path d="M57 172C70 220 109 172 165 241C216 172 251 218 277 166" fill="none" stroke="white" opacity=".92" stroke-width="1.6" stroke-dasharray="3 5" stroke-linecap="round"/>
  ${[
    [57, 172],
    [277, 166],
  ]
    .map(
      ([x, y]) =>
        `<circle cx="${x}" cy="${y}" r="10" fill="#fff" opacity=".32"/><circle cx="${x}" cy="${y}" r="4.5" stroke="white" stroke-width="2.5" fill="#6856ed"/>`,
    )
    .join('')}`
  }
  </g></svg>`
}
