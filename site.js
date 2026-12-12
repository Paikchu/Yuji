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
    const inset = Math.min(half * .25, 85);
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

function createVoiceDemo(motion) {
  const show = document.querySelector(".voice-show");
  const player = show.querySelector(".play-control");
  const choices = show.querySelector(".modes");
  const modes = [...choices.querySelectorAll("button")];
  const examples = [...show.querySelectorAll(".example")];
  const draw = createRibbons(show.querySelector("canvas"));
  const meter = show.querySelector(".meter");
  const bars = Array.from({ length: 18 }, () => meter.appendChild(document.createElement("i")));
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
    bars.forEach((bar, i) => {
      const amplitude = .26 + .67 * Math.sin(Math.PI * i / (bars.length - 1));
      const pulse = Math.sin(i * 1.17 + time * 6) * Math.cos(i * .32 - time * 4.8);
      bar.style.transform = "scaleY(" + (.14 + Math.abs(pulse) * amplitude) + ")";
    });
  }

  function select(index) {
    if (index === mode && completed) {
      // Replay the current example without replacing focused controls.
      for (const element of [examples[index], modes[index]]) {
        for (const effect of element.getAnimations({ subtree: true })) {
          if (effect.animationName) effect.currentTime = 0;
        }
      }
    }
    mode = index;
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
