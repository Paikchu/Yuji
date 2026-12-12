// Each column is one sample of the same signal. The dot grid marks the quieter tail.
function createSignal(canvas, bar) {
  const ctx = canvas.getContext("2d");
  if (!ctx) return () => {};
  let width, height, start, gradient;
  let time = 0;

  function resize() {
    width = canvas.clientWidth;
    height = canvas.clientHeight;
    start = bar.offsetWidth / 2 + 13;
    const ratio = Math.min(window.devicePixelRatio, 2);
    canvas.width = Math.round(width * ratio);
    canvas.height = Math.round(height * ratio);
    ctx.setTransform(ratio, 0, 0, ratio, canvas.width / 2, canvas.height / 2);
    ctx.lineCap = "round";
    gradient = ctx.createLinearGradient(start, 0, width / 2, 0);
    gradient.addColorStop(0, "#4bb591");
    gradient.addColorStop(.32, "#118465");
    gradient.addColorStop(.65, "#53be99");
    gradient.addColorStop(1, "#98c9ae88");
    paint(time);
  }

  function paint(seconds) {
    time = seconds;
    const half = width / 2;
    const span = half - start;
    const spacing = width > 800 ? 6 : 4;
    const max = Math.min(height * .44, 105, span * .42);
    ctx.clearRect(-half, -height / 2, width, height);
    for (const side of [-1, 1]) {
      ctx.save();
      ctx.scale(side, 1);
      ctx.strokeStyle = gradient;
      ctx.fillStyle = gradient;
      ctx.lineWidth = spacing * .45;
      for (let i = 0; i < span / spacing; i++) {
        const distance = i * spacing;
        const x = start + distance;
        const position = distance / span;
        const beat = seconds * 3.4 + side + position * 13;
        const pulse = .52 + .33 * Math.sin(beat) + .15 * Math.sin(beat * 2.7);
        const voice = Math.sin(i * .91 + seconds * 4.3) * Math.sin(i * 3.22 + seconds * 2.5);
        const envelope = Math.sin(Math.PI * position ** .77);
        const volume = (.2 + .8 * pulse) * (.31 + .69 * Math.abs(voice)) * envelope;
        const amplitude = 1 + max * volume;
        ctx.globalAlpha = .53 + volume * .45;
        ctx.beginPath();
        ctx.moveTo(x, -amplitude);
        ctx.lineTo(x, amplitude);
        ctx.stroke();
        for (let y = Math.ceil((amplitude + 4) / spacing) * spacing; y < max; y += spacing) {
          ctx.globalAlpha = .32 * (1 - y / max) * envelope;
          ctx.fillRect(x - .8, y - .8, 1.6, 1.6);
          ctx.fillRect(x - .8, -y - .8, 1.6, 1.6);
        }
      }
      ctx.restore();
    }
  }

  resize();
  const observer = new ResizeObserver(resize);
  observer.observe(canvas);
  observer.observe(bar);
  return paint;
}

// Match the Mac app's listening overlay with a simulated speech envelope.
function createVoiceMeter(canvas) {
  const ctx = canvas.getContext("2d");
  const colors = { primary: "#f6f2e8", counter: "#7ac9aa", echo: "#3e8b70", glow: "#52a88a" };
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

  return time => {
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
  const control = show.querySelector(".play-control");
  const drawSignal = createSignal(show.querySelector(".signal"), show.querySelector(".player"));
  const drawMeter = createVoiceMeter(show.querySelector(".meter"));
  const cancelled = show.querySelector(".cancelled");
  const output = show.querySelector(".written");
  const sentence = output.textContent;
  const characters = [...sentence];
  const typingStart = 640;
  const interval = 155;
  const duration = typingStart + characters.length * interval + 1350;

  output.setAttribute("aria-label", sentence);
  output.replaceChildren(...characters.map(letter => {
    const span = document.createElement("span");
    span.textContent = letter;
    span.setAttribute("aria-hidden", "true");
    return span;
  }));

  let elapsed = 0;
  let lastTime;
  let frame;
  let visible = false;
  let typed = -1;

  function paint() {
    drawMeter(elapsed / 1000);
    drawSignal(elapsed / 1000);
    const count = Math.min(characters.length, Math.max(0, Math.floor((elapsed - typingStart) / interval) + 1));
    if (count === typed) return;
    typed = count;
    for (let i = 0; i < characters.length; i++) {
      output.children[i].classList.toggle("typed", i < count);
      output.children[i].classList.toggle("current", i === count - 1);
    }
  }

  function tick(timestamp) {
    if (lastTime !== undefined) elapsed += timestamp - lastTime;
    lastTime = timestamp;
    if (elapsed >= duration) {
      setState("done");
      return;
    }
    paint();
    frame = requestAnimationFrame(tick);
  }

  const actions = {
    playing: ["暂停听写演示", "#i-pause"],
    paused: ["继续听写演示", "#i-play"],
    done: ["重播听写演示", "#i-replay"],
    cancelled: ["重播听写演示", "#i-replay"]
  };

  function sync() {
    cancelAnimationFrame(frame);
    lastTime = undefined;
    const playing = show.dataset.state === "playing" && visible && !document.hidden;
    show.toggleAttribute("data-running", playing);
    if (playing) frame = requestAnimationFrame(tick);
  }

  function setState(state) {
    show.dataset.state = state;
    output.hidden = state === "cancelled";
    cancelled.hidden = !output.hidden;
    if (state === "done") elapsed = duration;
    const [label, icon] = actions[state];
    control.title = label;
    control.setAttribute("aria-label", label);
    control.querySelector("use").setAttribute("href", icon);
    control.hidden = motion.matches && state !== "cancelled";
    paint();
    sync();
  }

  function reset() {
    elapsed = 0;
    setState(motion.matches ? "done" : "playing");
  }

  control.addEventListener("click", () => {
    if (show.dataset.state === "playing") setState("paused");
    else if (show.dataset.state === "paused") setState("playing");
    else reset();
  });
  show.querySelector(".cancel-input").addEventListener("click", () => setState("cancelled"));
  show.querySelector(".finish-input").addEventListener("click", () => setState("done"));
  new IntersectionObserver(([entry]) => {
    visible = entry.isIntersecting;
    sync();
  }).observe(show);
  motion.addEventListener("change", reset);
  document.addEventListener("visibilitychange", sync);
  reset();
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
