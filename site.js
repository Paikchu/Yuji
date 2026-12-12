// Each ribbon is a fan of Bézier curves sharing a narrow waist at the voice meter.
function createRibbons(canvas) {
  const context = canvas.getContext("2d");
  if (!context) return () => {};
  const { sin, cos } = Math;
  const layers = [
    { color: "#6ec399", alpha: .23, offset: -.63 },
    { color: "#147d61", alpha: .42, offset: .20 },
    { color: "#195947", alpha: .32, offset: .68 }
  ];
  let width;
  let height;
  let now = 0;
  let gradients;

  function resize() {
    width = canvas.clientWidth;
    height = canvas.clientHeight;
    const density = Math.min(window.devicePixelRatio, 2);
    canvas.width = Math.round(width * density);
    canvas.height = Math.round(height * density);
    context.setTransform(density, 0, 0, density, canvas.width / 2, canvas.height / 2);
    gradients = layers.map(({ color }) => {
      const gradient = context.createLinearGradient(0, 0, width / 2, 0);
      gradient.addColorStop(0, "#9ddac0");
      gradient.addColorStop(.48, color);
      gradient.addColorStop(.86, "#399c7b");
      gradient.addColorStop(1, color);
      return gradient;
    });
    draw(now);
  }

  function draw(time) {
    now = time;
    const half = width / 2;
    const lift = height * (width < 950 ? .265 : .32);
    const inset = Math.min(half * .25, 70);
    const span = half - inset;
    const count = width < 680 ? 36 : 62;
    context.clearRect(-half, -height / 2, width, height);
    for (const side of [-1, 1]) {
      context.save();
      context.scale(side, 1);
      context.translate(inset, 0);
      const phase = time * 1.16 + side * .95;
      const bend = sin(phase);
      const drift = cos(phase * .71);
      const peak = .56 + .043 * drift + .045 * side;
      const turn = -side;
      for (const [layer, { offset, alpha }] of layers.entries()) {
        context.strokeStyle = gradients[layer];
        context.globalAlpha = alpha;
        context.lineWidth = layer === 2 ? .9 : 1;
        for (let i = 0; i < count; i++) {
          const f = i / (count - 1);
          const z = f * 2 - 1;
          const twist = sin(f * Math.PI + .3 * bend);
          const crest = lift * turn * (offset + z * (.52 + bend * .086) + twist * .19 * drift);
          const trough = lift * turn * (-offset * .84 - z * .58 + twist * bend * .13);
          const x = span * (peak + z * .103 + .027 * layer);
          const waist = span * (.265 + offset * .048 + z * .037 + .014 * bend);
          const y = lift * (z * .125 + .097 * bend + offset * .19 * turn);
          const slope = lift * (.12 * z + .10 * offset * turn + .018 * drift);
          context.beginPath();
          context.moveTo(0, z * 3);
          context.bezierCurveTo(waist * .6, -slope * 1.9, waist - span * .08, y - slope, waist, y);
          context.bezierCurveTo(waist + span * .08, y + slope, x - span * .11, crest, x, crest);
          context.bezierCurveTo(x + span * .17, crest, span * .90, trough, span * 1.14, trough);
          context.stroke();
        }
      }
      context.restore();
    }
  }
  resize();
  new ResizeObserver(resize).observe(canvas);
  return draw;
}

// Use VoiceBar's point coordinates, mode colors and three tapered acoustic curves.
// The landing page supplies a simulated speech envelope.
const voiceModes = [
  { label: "", primary: "#f6f2e8", counter: "#7ac9aa", echo: "#3e8b70", glow: "#52a88a" },
  { label: "自动翻译", primary: "#e6f5ee", counter: "#74aef7", echo: "#4b82d4", glow: "#64a2ec" },
  { label: "改写", primary: "#faf3e2", counter: "#eeb86b", echo: "#c7863d", glow: "#dfa558" }
];

function createVoiceMeter(canvas) {
  const ctx = canvas.getContext("2d");
  if (!ctx) return () => {};
  const { sin, cos, PI, tanh } = Math;
  const steps = 48;
  const halfWidths = new Float32Array(steps + 1);
  const paths = Array.from({ length: 3 }, () => new Float32Array(steps + 1));
  const x = i => 25 + 52 * i / steps;
  ctx.setTransform(4, 0, 0, -4, 0, canvas.height);
  ctx.lineJoin = "round";
  ctx.lineCap = "round";

  function ribbon(points, color, thickness, opacity, bloom, highlight = false) {
    const line = new Path2D();
    const body = new Path2D();
    for (let i = 0; i <= steps; i++) {
      line.lineTo(x(i), points[i]);
      const taper = sin(PI * i / steps) ** .72;
      halfWidths[i] = thickness * taper * (.76 + Math.abs(points[i] - 13) * .055);
      body.lineTo(x(i), points[i] + halfWidths[i]);
    }
    for (let i = steps; i >= 0; i--) {
      body.lineTo(x(i), points[i] - halfWidths[i]);
    }
    const gradient = ctx.createLinearGradient(25, 0, 77, 0);
    gradient.addColorStop(0, color + "47");
    gradient.addColorStop(.5, color);
    gradient.addColorStop(1, color + "47");
    ctx.strokeStyle = color;
    ctx.globalAlpha = bloom;
    ctx.lineWidth = 2.6;
    ctx.stroke(line);
    ctx.globalAlpha = opacity;
    ctx.fillStyle = gradient;
    ctx.fill(body);
    if (highlight) {
      ctx.strokeStyle = "#fffdf5";
      ctx.globalAlpha = .52;
      ctx.lineWidth = .58;
      ctx.stroke(line);
    }
  }

  return (time, colors) => {
    const level = .7 + .16 * sin(5 * time) + .1 * cos(8.8 * time);
    const phaseA = time * 6.6 + .45;
    const phaseB = time * 8.3 + 1.15;
    const [echo, counter, primary] = paths;
    for (let i = 0; i <= steps; i++) {
      const u = i / steps;
      const angle = 2 * PI * u;
      const envelope = sin(PI * u) ** 1.18 * level;
      const a = .72 * sin(1.35 * angle - phaseA) + .34 * sin(2.45 * angle + .62 * phaseA);
      const b = -.7 * sin(1.65 * angle + phaseB) + .36 * cos(2.85 * angle - .68 * phaseB);
      const c = .78 * sin(1.15 * angle - .78 * phaseA + .95) + .25 * cos(2 * angle + .4 * phaseB);
      primary[i] = 13 + 9.4 * tanh(envelope * 7.6 * (.65 + .55 * level) * a / 9.4);
      counter[i] = 13 + 9.4 * tanh(envelope * 7.2 * 1.1 * b / 9.4);
      echo[i] = 13 + 9.4 * tanh(envelope * 6.5 * c / 9.4);
    }
    ctx.clearRect(0, 0, 102, 26);
    ctx.globalCompositeOperation = "lighter";
    const glow = ctx.createRadialGradient(51, 13, 1, 51, 13, 30);
    glow.addColorStop(0, colors.glow);
    glow.addColorStop(1, colors.glow + "00");
    ctx.globalAlpha = .08 + .22 * level;
    ctx.fillStyle = glow;
    ctx.fillRect(0, 0, 102, 26);
    ctx.globalAlpha = .38;
    ctx.fillStyle = colors.primary;
    for (const anchor of [25, 77]) {
      ctx.beginPath();
      ctx.arc(anchor, 13, .75, 0, 2 * PI);
      ctx.fill();
    }
    ribbon(echo, colors.echo, .72 + .28 * level, .44 + .18 * level, .1 * level);
    ribbon(counter, colors.counter, .78 + .36 * level, .86 + .12 * level, .14 + .18 * level);
    ribbon(primary, colors.primary, .85 + .38 * level, .90, .13 + .20 * level, true);
  };
}

function createVoiceDemo(motion) {
  const show = document.querySelector(".voice-show");
  const player = show.querySelector(".play-control");
  const choices = show.querySelector(".modes");
  const modes = [...choices.querySelectorAll("button")];
  const examples = [...show.querySelectorAll(".example")];
  const draw = createRibbons(show.querySelector(".ribbons"));
  const drawMeter = createVoiceMeter(show.querySelector(".meter"));
  const recorder = show.querySelector(".player");
  const badge = recorder.querySelector(".mode-badge");
  const cancelled = show.querySelector(".cancelled");
  let mode = 0;
  let waveTime = 0;
  let last;
  let frame;
  let inView = false;
  let paused = false;
  let completed = false;
  let automatic = true;

  function paint() {
    const time = waveTime / 1000;
    draw(time);
    drawMeter(time, voiceModes[mode]);
  }

  function select(index) {
    mode = index;
    cancelled.hidden = true;
    const colors = voiceModes[mode];
    badge.textContent = colors.label;
    recorder.style.setProperty("--accent", colors.counter);
    recorder.style.setProperty("--glow", colors.glow + "35");
    choices.style.setProperty("--mode", mode);
    modes.forEach((choice, i) => {
      choice.setAttribute("aria-pressed", String(i === mode));
      examples[i].toggleAttribute("data-active", i === mode);
      examples[i].setAttribute("aria-hidden", String(i !== mode));
    });
  }

  function tick(timestamp) {
    const delta = last === undefined ? 0 : Math.min(timestamp - last, 80);
    waveTime += delta;
    last = timestamp;
    paint();
    frame = requestAnimationFrame(tick);
  }

  function sync() {
    cancelAnimationFrame(frame);
    last = undefined;
    player.hidden = motion.matches;
    const running = !paused && !completed && !motion.matches && inView && !document.hidden;
    show.toggleAttribute("data-running", running);
    show.toggleAttribute("data-complete", completed);
    player.setAttribute("aria-label", completed ? "重播演示" : paused ? "继续演示" : "暂停演示");
    player.querySelector("use").setAttribute("href", completed ? "#i-replay" : paused ? "#i-play" : "#i-pause");
    paint();
    if (running) frame = requestAnimationFrame(tick);
  }

  // The visible progress line is also the playback clock, including pause and slow motion.
  choices.addEventListener("animationend", event => {
    if (event.animationName !== "sample-progress" || event.target !== modes[mode]) return;
    if (automatic && mode < modes.length - 1) {
      select(mode + 1);
    } else {
      completed = true;
      sync();
    }
  });

  modes.forEach((button, index) => {
    const example = examples[index];
    example.hidden = false;
    const output = example.querySelector(".written");
    const phrase = output.firstChild.textContent;
    const chunks = output.lang === "en" ? phrase.match(/\S+\s*/g) : [...phrase];
    const interval = output.lang === "en" ? 175 : 105;
    output.style.setProperty("--interval", interval + "ms");
    const words = chunks.map((text, order) => {
      const span = document.createElement("span");
      span.className = "part";
      span.textContent = text;
      span.style.setProperty("--delay", (460 + order * interval) + "ms");
      return span;
    });
    output.firstChild.replaceWith(...words);
    output.style.setProperty("--written", (460 + chunks.length * interval) + "ms");
    button.addEventListener("click", () => {
      if (index === mode && !completed) return;
      automatic = false;
      select(index);
      completed = false;
      paused = false;
      sync();
    });
  });
  function endInput(cancel) {
    automatic = false;
    paused = false;
    completed = true;
    cancelled.hidden = !cancel;
    sync();
  }

  recorder.querySelector(".cancel-input").addEventListener("click", () => endInput(true));
  recorder.querySelector(".finish-input").addEventListener("click", () => endInput(false));
  player.addEventListener("click", () => {
    if (completed) {
      select(automatic ? 0 : mode);
      completed = false;
    } else paused = !paused;
    sync();
  });
  choices.hidden = false;
  select(0);
  sync();
  new IntersectionObserver(([entry]) => {
    inView = entry.isIntersecting;
    sync();
  }).observe(show);
  motion.addEventListener("change", () => {
    // Restoring motion recreates the CSS timelines at the beginning of the example.
    cancelled.hidden = true;
    paused = false;
    completed = false;
    sync();
  });
  document.addEventListener("visibilitychange", sync);
}

(() => {
  if (!("IntersectionObserver" in window) || !("ResizeObserver" in window)) return;

  const motion = window.matchMedia("(prefers-reduced-motion: reduce)");
  const chapters = [...document.querySelectorAll(".chapter")];
  const links = [...document.querySelectorAll(".index-links a")];
  const players = new Map();

  // Only animate navigation from a link, never scroll through the whole page on load.
  document.addEventListener("click", event => {
    if (!event.target.closest('a[href^="#"]')) return;
    document.documentElement.classList.add("link-scroll");
    requestAnimationFrame(() => document.documentElement.classList.remove("link-scroll"));
  });

  document.body.classList.add("enhanced");
  createVoiceDemo(motion);
  document.querySelectorAll(".sound").forEach(sound => {
    [6, 13, 20, 11, 16, 23, 8, 16, 10].forEach((height, index) => {
      const bar = document.createElement("i");
      bar.style.setProperty("--h", height + "px");
      bar.style.setProperty("--d", -index * 83 + "ms");
      sound.appendChild(bar);
    });
  });

  const entrance = new IntersectionObserver(entries => {
    for (const { isIntersecting, target } of entries) {
      if (!isIntersecting) continue;
      target.classList.remove("entering");
      entrance.unobserve(target);
    }
  }, { rootMargin: "0px 0px -6%" });
  for (const section of [...chapters, document.querySelector(".install")]) {
    if (section.getBoundingClientRect().top > innerHeight) {
      section.classList.add("entering");
      entrance.observe(section);
    }
  }

  // Each example has three readable frames. Leaving the viewport preserves its place.
  function createPlayer(demo) {
    const button = demo.querySelector(".demo-control");
    const label = button.querySelector("span");
    const icon = button.querySelector("use");
    const name = demo.getAttribute("aria-label");
    const steps = demo.querySelectorAll(".step");
    let step;
    let visible = false;

    function updatePlayback() {
      demo.toggleAttribute("data-playing", visible && !document.hidden && step < 2);
    }

    function showStep(next) {
      step = next;
      demo.dataset.step = String(step);
      const action = step === 2 ? "重播" : "查看结果";
      label.textContent = action;
      icon.setAttribute("href", step === 2 ? "#i-replay" : "#i-end");
      button.setAttribute("aria-label", action + " · " + name);
      updatePlayback();
    }

    function configure() {
      button.hidden = motion.matches;
      showStep(motion.matches ? 2 : 0);
    }

    demo.addEventListener("animationend", event => {
      if (event.animationName !== "progress" || step === 2) return;
      if (steps[step].contains(event.target)) showStep(step + 1);
    });
    button.addEventListener("click", () => showStep(step === 2 ? 0 : 2));

    configure();
    return {
      setVisible(value) {
        visible = value;
        updatePlayback();
      },
      updatePlayback,
      configure
    };
  }

  const sceneObserver = new IntersectionObserver(entries => {
    for (const entry of entries) {
      players.get(entry.target).setVisible(entry.isIntersecting && entry.intersectionRatio >= .48);
    }
  }, { threshold: [0, .48] });

  for (const chapter of chapters) {
    const scene = chapter.querySelector(".scene");
    players.set(scene, createPlayer(chapter.querySelector(".demo")));
    sceneObserver.observe(scene);
  }
  document.addEventListener("visibilitychange", () => players.forEach(player => player.updatePlayback()));
  motion.addEventListener("change", () => players.forEach(player => player.configure()));

  // Track the section at one reading line, including after a resize or an anchor jump.
  let indexObserver;
  function observeIndex() {
    indexObserver?.disconnect();
    const line = Math.round(window.innerHeight * .45);
    const active = new Set();
    indexObserver = new IntersectionObserver(entries => {
      for (const entry of entries) {
        if (entry.isIntersecting) active.add(entry.target);
        else active.delete(entry.target);
      }
      const current = chapters.find(chapter => active.has(chapter));
      for (const link of links) {
        if (current && link.hash === "#" + current.id) link.setAttribute("aria-current", "location");
        else link.removeAttribute("aria-current");
      }
    }, { rootMargin: `-${line}px 0px -${window.innerHeight - line - 1}px 0px` });
    chapters.forEach(chapter => indexObserver.observe(chapter));
  }
  observeIndex();
  window.addEventListener("resize", observeIndex);
})();
