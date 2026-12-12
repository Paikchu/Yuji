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
    const span = half;
    const count = width < 680 ? 36 : 62;
    context.clearRect(-half, -height / 2, width, height);
    for (const side of [-1, 1]) {
      context.save();
      context.scale(side, 1);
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
  new ResizeObserver(resize).observe(canvas.parentElement);
  return draw;
}

// FileTaskPanel.swift — render from the demo clock so replay and scrubbing share the same frames.
function createTaskPanel(host) {
  const panel = document.createElement("div");
  panel.className = "task-panel";
  panel.hidden = true;
  panel.innerHTML = `
    <div class="task-content">
      <button type="button" class="task-cancel" aria-label="取消任务" title="取消任务">
        <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M7.65 7.65l8.7 8.7M16.35 7.65l-8.7 8.7"/></svg>
      </button>
      <span class="task-document" hidden aria-hidden="true">
        <svg viewBox="0 0 24 24"><path d="M8 3.5h10q2 0 2 2v11q0 2-2 2h-8q-2 0-2-2Zm-3 3H4q-1 0-1 2v11q0 2 2 2h9q1 0 1-1"/></svg>
      </span>
      <span class="task-copy">
        <span class="task-heading"><span class="task-title"></span><span class="task-counter"></span></span>
        <span class="task-detail"></span>
      </span>
      <span class="task-ring" role="progressbar" aria-label="执行进度">
        <svg viewBox="0 0 34 34" aria-hidden="true">
          <circle cx="17" cy="17" r="15.875" stroke="white" stroke-opacity=".15"/>
          <circle cx="17" cy="17" r="15.875" class="task-arc" stroke-linecap="round"/>
        </svg>
        <svg class="task-result" viewBox="0 0 34 34" aria-hidden="true" hidden>
          <path d="M10.8 17.1 15.1 22 23.6 11.7"/>
        </svg>
        <span class="task-percent"></span>
      </span>
    </div>`;
  host.append(panel);
  const get = name => panel.querySelector(".task-" + name);
  const cancel = get("cancel"), documentIcon = get("document"), title = get("title");
  const counter = get("counter"), detail = get("detail"), ring = get("ring");
  const arc = get("arc"), percent = get("percent"), result = get("result");
  const circumference = 2 * Math.PI * 15.875;

  // SwiftUI's easeOut (0, 0, .58, 1) evaluated at a given time instead of a CSS transition.
  function opening(t) {
    if (t <= 0 || t >= 1) return t <= 0 ? 0 : 1;
    let a = 0, b = 1;
    for (let i = 0; i < 14; i++) {
      const u = (a + b) / 2;
      if (u * u * (1.74 - .74 * u) < t) a = u;
      else b = u;
    }
    const u = (a + b) / 2;
    return u * u * (3 - 2 * u);
  }
  // Each photograph is processed independently. Keep the original files on the desktop.
  const stages = [
    [0, "生成脚本", "1/5 轮", "3 个文件", null],
    [950, "文件处理", "1/3 份", "01.png", .02],
    [1600, "文件处理", "1/3 份", "01.png", 1 / 3],
    [1800, "文件处理", "2/3 份", "02.png", .35],
    [2350, "文件处理", "2/3 份", "02.png", 2 / 3],
    [2550, "文件处理", "3/3 份", "03.png", .69],
    [3050, "核对结果", "3/3 份", "03.png", .99],
    [3550, "文件处理", "", "已保存 3 个，失败 0 个", 1]
  ];
  let previousStage, previousOpen, previousAngle, wasCancelled;
  return (ms, reduced) => {
    if (panel.hidden !== (ms < 0)) panel.hidden = ms < 0;
    if (ms < 0) return;
    const open = reduced ? 1 : opening(ms / 230);
    if (open !== previousOpen) {
      panel.style.setProperty("--task-open", open);
      previousOpen = open;
    }
    const stage = stages.findLast(([start]) => ms >= start);
    const [, name, count, info, fraction] = stage;
    const cancelled = host.hasAttribute("data-aborted");
    const finished = cancelled || fraction === 1;
    if (stage !== previousStage || cancelled !== wasCancelled) {
      title.textContent = name;
      counter.textContent = count;
      counter.hidden = !count || cancelled;
      detail.textContent = cancelled ? "已取消" : info;
      cancel.hidden = finished;
      documentIcon.hidden = !finished;
      result.toggleAttribute("hidden", !finished);
      ring.classList.toggle("cancelled-task", cancelled);
      result.querySelector("path").setAttribute("d", cancelled ? "M11 17h12" : "M10.8 17.1 15.1 22 23.6 11.7");
      const value = Math.min(99, Math.round(100 * fraction));
      percent.textContent = finished || fraction === null ? "" : value + "%";
      arc.setAttribute("stroke-dasharray", finished ? "none" : (fraction ?? .28) * circumference + " " + circumference);
      if (cancelled || fraction === null) ring.removeAttribute("aria-valuenow");
      else ring.setAttribute("aria-valuenow", finished ? 100 : value);
      ring.setAttribute("aria-valuetext", cancelled ? "已取消" : finished ? "处理完成" : percent.textContent || "正在执行");
      previousStage = stage;
      wasCancelled = cancelled;
    }
    // FileProgressRing samples the indeterminate arc at 30 Hz and turns 300 degrees per second.
    const angle = !finished && fraction === null && !reduced ? Math.floor(ms * .03) * 10 : -90;
    if (angle !== previousAngle) {
      arc.setAttribute("transform", "rotate(" + angle + " 17 17)");
      previousAngle = angle;
    }
  };
}

// VoiceBar geometry is in Mac points. All five recording states use the same capsule.
const clamp = x => Math.max(0, Math.min(1, x));
function smooth(t) {
  const u = clamp(t);
  return u * u * (3 - 2 * u);
}

const voiceModes = {
  dictation: { color: "#75edc4", icon: "mic" },
  files: { color: "#ffc47d", icon: "file", prompt: "请说处理要求" },
  translate: { color: "#8ac7ff", icon: "language" },
  rewrite: { color: "#ffc47d", icon: "edit", prompt: "请说改写要求" },
  compose: { color: "#ffc47d", icon: "edit", prompt: "请说要写什么" }
};

// Sample at 60 Hz so seeking, replay and high refresh rates give the same bars.
// Use VoiceMeter's frequency bands, per-column delay, attack and decay.
function speechEnvelope() {
  const weights = [.24, .49, .37, .78, .55, .92, 1, .61, .85, .52, .74, .42, .23];
  const levels = weights.map(() => 0);
  const samples = [], frames = [];
  for (let i = 0; i < 300; i++) {
    const t = i / 60;
    const volume = clamp(.43 + .22 * Math.sin(t * 15) + .1 * Math.sin(t * 32) + .09 * Math.cos(t * 47));
    samples.push([volume, volume * 1.05, volume * .94, Math.max(0, volume - .14) * 1.15]);
    frames.push(weights.map((weight, j) => {
      const delay = Math.abs(j - 6) + (j < 6 ? 1 : 0);
      const sample = samples[Math.max(0, i - delay)];
      const energy = Math.max(0, sample[0] * .38 + sample[1 + j % 3] * 1.28 - .04);
      const target = weight * Math.min(1, energy * (.32 + .85 * energy));
      const tau = target > levels[j] ? .018 : .060;
      levels[j] += (target - levels[j]) * (1 - Math.exp(-1 / (60 * tau)));
      return levels[j];
    }));
  }
  return frames;
}
const speech = speechEnvelope();
const handoff = 820;
const delivery = 1260;
const arrival = delivery + 140;

function createBar(host, withTasks = false) {
  const task = withTasks ? createTaskPanel(host) : null;
  const bar = document.createElement("div");
  bar.className = "voice-bar";
  bar.innerHTML = `
    <svg class="meter" aria-hidden="true">
      <g class="columns" fill="currentColor">${'<rect width="2" rx="1"/>'.repeat(13)}</g>
      <use class="mode-icon" width="20" height="20" y="4" color="white" fill="white"/>
      <g class="progress-ring" fill="none" stroke-width="2" stroke-linecap="round">
        <circle r="9.5" stroke="white" stroke-opacity=".18"/>
        <circle class="voice-progress" r="9.5" stroke="currentColor" transform="rotate(-90)"/>
        <path class="voice-check" d="M-4.5 0 -1.5 3 4.5-3" stroke="currentColor" stroke-linejoin="round"/>
      </g>
    </svg>
    <button type="button" class="ring-cancel" hidden aria-label="正在识别文件操作，点击取消" title="取消文件操作"></button>
    <button type="button" class="cancel-input" aria-label="取消本次演示" title="取消">
      <svg viewBox="0 0 20 20" aria-hidden="true"><path d="M6.5 6.5l7 7m-7 0 7-7"/></svg>
    </button>
    <button type="button" class="finish-input" aria-label="结束录音演示" title="结束录音">
      <svg viewBox="0 0 20 20" aria-hidden="true">
        <circle cx="10" cy="10" r="9.3" fill-opacity=".09" stroke="currentColor" stroke-width="1.4"/>
        <rect x="6.25" y="6.25" width="7.5" height="7.5" rx="1.6"/>
      </svg>
    </button>`;
  host.append(bar);
  const meter = bar.querySelector(".meter");
  const columns = [...meter.querySelectorAll(".columns rect")];
  const icon = bar.querySelector(".mode-icon");
  const ring = bar.querySelector(".progress-ring");
  const arc = bar.querySelector(".voice-progress");
  const check = bar.querySelector(".voice-check");
  const finish = bar.querySelector(".finish-input");
  const cancel = bar.querySelector(".cancel-input");
  const ringCancel = bar.querySelector(".ring-cancel");
  const metrics = getComputedStyle(host);
  const recordWidth = Number(metrics.getPropertyValue("--record-width"));
  const recordHeight = Number(metrics.getPropertyValue("--record-height"));
  let mode, lastWidth;

  function setMode(next) {
    mode = next;
    bar.style.setProperty("--tint", next.color);
    icon.setAttribute("href", "#voice-" + next.icon);
    bar.title = next.prompt || "";
    cancel.setAttribute("aria-label", next.prompt ? next.prompt + "，取消本次演示" : "取消本次演示");
  }

  function resize(width) {
    if (lastWidth === width) return;
    lastWidth = width;
    bar.style.setProperty("--bar-width", width);
    meter.setAttribute("viewBox", `0 0 ${width} ${recordHeight}`);
    icon.setAttribute("x", width / 2 - 10);
    ring.setAttribute("transform", `translate(${width / 2} ${recordHeight / 2})`);
  }

  function drawProgress(t, fold, file, reduced) {
    // VoiceJourney stops at the confirmed stage. A file command hands off
    // directly to the task panel, without a premature completion check.
    const position = .55 * smooth((t - 210) / 240) + .10 * smooth((t - 510) / 240)
      + (file ? 0 : .23 * smooth((t - 940) / 240));
    const start = Math.max(.08, position);
    const progress = file ? start : start + (1 - start) * smooth((t - delivery) / 140);
    ring.style.opacity = smooth((fold - .25) / .55);
    arc.setAttribute("stroke-dasharray", (2 * Math.PI * 9.5 * progress) + " 60");
    const age = t - arrival;
    const rise = smooth(age / 110), settle = smooth((age - 110) / 110);
    const scale = reduced ? 1 : .35 + .81 * rise - .16 * settle;
    check.setAttribute("transform", "scale(" + scale + ")");
    check.style.opacity = file ? 0 : smooth(age / 60);
  }

  function drawMeter(elapsed, listening) {
    const levels = speech[Math.floor(elapsed * .06) % speech.length];
    const live = clamp(3 * listening - 2);
    const center = lastWidth / 2;
    const step = 3.5 - .5 * listening;
    columns.forEach((column, i) => {
      const offset = i - 6;
      const opacity = Math.min(1, .74 + levels[i] - .045 * Math.abs(offset));
      column.style.opacity = offset === 0 || Math.abs(offset) > 5 ? 0 : live * opacity;
      if (!live) return;
      const x = center + offset * step + Math.sign(offset) * 10 * listening;
      const height = 2 + levels[i] * 16 * live;
      column.setAttribute("x", x - 1);
      column.setAttribute("y", (recordHeight - height) / 2);
      column.setAttribute("height", height);
    });
  }

  return (name, elapsed, listen, reduced = false) => {
    const next = voiceModes[name];
    if (next && mode !== next) setMode(next);
    const file = name === "files";
    const t = elapsed - listen;
    task?.(file ? t - handoff : -1, reduced);
    const end = file ? handoff : arrival + 440;
    bar.hidden = !next || elapsed < 0 || t >= end + 100;
    if (bar.hidden) return;

    const remaining = reduced ? 0 : (1 - clamp(elapsed / 160)) ** 3;
    const fold = smooth(t / 240);
    const listening = 1 - fold;
    resize(recordHeight + (recordWidth - recordHeight) * listening);
    bar.style.opacity = (1 - .75 * remaining) * (1 - clamp((t - end) / 100));
    bar.style.transform = remaining ? `translateY(${remaining * 10.71}%) scale(${1 - .06 * remaining})` : "";

    cancel.disabled = finish.disabled = t >= 0;
    cancel.style.opacity = finish.style.opacity = clamp(4 * listening - 3);
    ringCancel.hidden = !file || t < 0 || t >= handoff;
    icon.style.opacity = clamp(2 * listening - 1 - fold);
    drawMeter(Math.min(elapsed, listen), listening);
    drawProgress(t, fold, file, reduced);
  };
}

// One clock per demo: seeking, pausing, tab changes and off-screen time all share
// the same playhead. With reduced motion the buttons select still frames.
function playback(element, motion, duration, render, onEnd, minimumTime = () => 0) {
  let position = 0, visible = false, paused = false, last, frame;
  const running = () => visible && !paused && !document.hidden && !motion.matches && position < duration;
  function tick(now) {
    position = Math.min(duration, position + (last ? Math.min(100, now - last) : 0));
    position = Math.max(position, minimumTime());
    last = now;
    render(position);
    if (position < duration) frame = requestAnimationFrame(tick);
    else if (!onEnd?.()) sync();
  }

  function sync() {
    cancelAnimationFrame(frame);
    last = 0;
    const done = position >= duration;
    element.toggleAttribute("data-playing", running());
    element.toggleAttribute("data-ended", done);
    element.toggleAttribute("data-paused", paused);
    render(position);
    if (running()) frame = requestAnimationFrame(tick);
  }

  function seek(ms, toPause = false, length = duration) {
    duration = length;
    position = Math.min(ms, length);
    paused = toPause;
    sync();
  }

  document.addEventListener("visibilitychange", sync);
  new IntersectionObserver(([entry]) => {
    visible = entry.isIntersecting && entry.intersectionRatio >= .28;
    sync();
  }, { threshold: [0, .28] }).observe(element);
  return seek;
}

function createVoiceDemo(motion) {
  const show = document.querySelector(".voice-show");
  const choices = show.querySelector(".modes");
  const modes = [...choices.querySelectorAll("button")];
  const examples = [...show.querySelectorAll(".example")];
  const controls = show.querySelector(".hero-controls");
  const clip = show.querySelector(".clip-sample");
  const cancelled = show.querySelector(".cancelled");
  const drawWave = createRibbons(show.querySelector(".ribbons"));
  const host = show.querySelector(".bar-host");
  const drawBar = createBar(host, true);
  choices.style.setProperty("--mode-count", modes.length);
  let index, name, listen, result, duration, automatic = true, wave = 0, last, lastWave = -100, stopped = false;
  function render(ms) {
    if (!ms) {
      stopped = false;
      cancelled.hidden = true;
    }
    const still = motion.matches;
    // Dragging focus between modes should never restart the decorative wave.
    if (ms > last && !still) wave += Math.min(ms - last, 100);
    last = ms;
    // Redraw the wider, decorative canvas at 30 fps. Keep the bar at display rate.
    if (still || wave - lastWave >= 1000 / 30 - 1) {
      drawWave(still ? 1.4 : wave / 1000);
      lastWave = wave;
    }
    modes[index].style.setProperty("--fraction", still ? 1 : ms / duration);
    const aborted = host.hasAttribute("data-aborted");
    if (aborted && ms === duration) {
      stopped = true;
      cancelled.hidden = false;
    }
    const ready = !aborted && (still || ms >= result);
    show.toggleAttribute("data-result", ready && !stopped);
    const idle = !stopped && (still || (!automatic && ms === duration));
    clip.hidden = name !== "clipboard";
    const file = name === "files";
    const time = stopped ? -1 : idle ? (file ? result : 1050) : ms;
    drawBar(name, time, listen, still);
    if (host.inert !== (still || stopped)) host.inert = still || stopped;
  }
  const seek = playback(show, motion, 1, render, () => {
    if (!automatic) return false;
    select((index + 1) % modes.length);
    return true;
  });

  function select(i) {
    host.removeAttribute("data-aborted");
    index = i;
    name = examples[i].dataset.name;
    show.dataset.mode = name;
    listen = name === "dictation" ? 3300 : 2600;
    result = name === "files" ? listen + handoff + 3550
      : name === "clipboard" ? 2500 : listen + delivery;
    duration = result + 3000;
    cancelled.hidden = true;
    stopped = false;
    choices.style.setProperty("--mode", i);
    modes.forEach((button, j) => {
      button.setAttribute("aria-pressed", String(j === i));
    });
    for (const example of examples) {
      const active = example.dataset.name === name;
      example.toggleAttribute("data-active", active);
      example.inert = !active;
      example.setAttribute("aria-hidden", String(!active));
    }
    seek(0, false, duration);
  }
  examples.forEach(example => { example.hidden = false; });
  modes.forEach((button, i) => {
    button.addEventListener("click", () => {
      automatic = false;
      select(i);
    });
  });
  show.addEventListener("click", event => {
    if (event.target.closest(".finish-input")) {
      seek(listen);
    } else if (event.target.closest(".task-cancel")) {
      automatic = false;
      host.setAttribute("data-aborted", "");
      seek(result);
    } else if (event.target.closest(".cancel-input, .ring-cancel")) {
      automatic = false;
      cancelled.hidden = false;
      stopped = true;
      seek(duration);
    }
  });
  motion.addEventListener("change", () => select(index));
  controls.hidden = false;
  select(0);
}

// A scroll stop selects a scene. Its short animation finishes even when the reader stops scrolling.
function setupStory(motion) {
  const track = document.querySelector(".story-track");
  const find = selector => track.querySelector(selector);
  const screen = find(".story-screen");
  const articles = [...track.querySelectorAll("article")];
  const progress = find(".story-progress");
  const back = find(".back"), forward = find(".forward");
  const again = find(".again"), caption = find(".story-quote"), install = find(".story-install");
  const stops = [], links = [];
  for (const [n, article] of articles.entries()) {
    const stop = document.createElement("div");
    stop.className = "story-stop";
    stop.id = article.dataset.id;
    stop.style.setProperty("--n", n);
    stop.setAttribute("aria-hidden", "true");
    track.append(stop);
    stops.push(stop);
    const link = document.createElement("a");
    link.href = "#" + stop.id;
    link.title = article.querySelector(".chapter-label").lastChild.textContent;
    link.setAttribute("aria-label", (n + 1) + " · " + link.title);
    progress.append(link);
    links.push(link);
  }
  track.style.setProperty("--intervals", stops.length - 1);
  track.classList.add("story-enabled");
  const scene = createStoryDemo(screen);
  let active = -1, enteredAt = 0, floor = 0, duration = 0;
  const seek = playback(screen, motion, 0, ms => {
    if (active < 0) return;
    links[active].style.setProperty("--elapsed", motion.matches ? 1 : ms / duration);
    scene.draw(ms, motion.matches);
    if (active === stops.length - 1 && ms >= 4640) {
      const line = caption.querySelector("span");
      if (!line.dataset.reply) {
        const reply = document.createElement("span");
        reply.dataset.reply = "true";
        reply.textContent = "“三张都收到了，谢谢。周五见！”";
        line.replaceWith(reply);
      }
    }
  }, null, () => floor);

  function select(n, position = n, replay = false) {
    if (n === active && !replay) return;
    const returning = n < active;
    track.style.setProperty("--dir", returning ? -1 : 1);
    active = n;
    enteredAt = position;
    floor = 0;
    find(".scroll-hint").hidden = n !== 0;
    const article = articles[n];
    articles.forEach((a, i) => a.classList.toggle("active", i === n));
    links.forEach((link, i) => {
      if (i === n) link.setAttribute("aria-current", "step");
      else link.removeAttribute("aria-current");
      link.classList.toggle("visited", i < n);
    });
    const number = i => String(i).padStart(2, "0");
    find(".story-count").textContent = number(n + 1) + " / " + number(stops.length);
    back.disabled = n === 0;
    forward.hidden = n === stops.length - 1;
    install.hidden = !forward.hidden;
    if (forward.hidden && document.activeElement === forward) install.focus({ preventScroll: true });
    again.hidden = motion.matches;
    caption.classList.toggle("speech", article.hasAttribute("data-voice"));
    const cue = document.createElement("span");
    cue.textContent = article.querySelector(".cue").textContent;
    caption.querySelector("span").replaceWith(cue);
    duration = scene.open(article);
    // A reader going back sees the result they left. Replay always starts with the input.
    const review = { files: 8550, clipboard: 2350 };
    const frame = review[article.dataset.id] ?? duration;
    const time = motion.matches || returning ? frame : 0;
    seek(time, false, motion.matches ? time : duration);
  }

  // Fractional positions avoid losing a stop to rounding on phones and trackpads.
  function followScroll() {
    const first = stops[0].getBoundingClientRect().top;
    const stride = stops[1].getBoundingClientRect().top - first;
    const position = stride ? -first / stride : 0;
    const n = Math.max(0, Math.min(stops.length - 1, Math.round(position)));
    select(n, position);
    // Readers can move the action along by scrolling. Never rewind a scene on small trackpad rebounds.
    const end = n + (n === stops.length - 1 ? .32 : .46);
    const from = Math.max(n - .5, enteredAt);
    if (end > from) floor = Math.max(floor, duration * clamp((position - from) / (end - from)));
  }
  function go(n) {
    if (n < 0 || n >= stops.length) return;
    stops[n].scrollIntoView({ block: "start", behavior: "instant" });
    select(n);
  }
  links.forEach((link, n) => link.addEventListener("click", event => {
    if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
    event.preventDefault();
    go(n);
  }));
  back.addEventListener("click", () => go(active - 1));
  forward.addEventListener("click", () => go(active + 1));
  again.addEventListener("click", () => select(active, active, true));
  motion.addEventListener("change", () => select(active, active, true));
  window.addEventListener("scroll", followScroll, { passive: true });
  new ResizeObserver(followScroll).observe(track);
  followScroll();
}

function createStoryDemo(screen) {
  const elements = new Map();
  function find(selector) {
    if (!elements.has(selector)) elements.set(selector, screen.querySelector(selector));
    return elements.get(selector);
  }
  const drawBar = createBar(find(".bar-host"), true);
  const letter = find(".letter"), pointer = find(".pointer"), box = find(".marquee");
  const prefs = find(".pref-body"), word = find(".pref-type");
  const history = find(".history-window"), query = find(".history-search span");
  const mail = find(".mail"), wording = find(".wording");
  const fileWindow = find(".job-files");
  const tiles = [...screen.querySelectorAll(".file-tile")];
  const toggle = (el, name, on) => el.classList.toggle(name, on);
  const text = (el, value) => { if (el.textContent !== value) el.textContent = value; };
  const voice = {
    // time to focus the destination, then time spent speaking
    dictation: [750, 2450], rewrite: [1550, 1550], compose: [830, 2200],
    translate: [650, 2210], files: [1850, 2020]
  };
  const lengths = {
    brief: 2100, dictionary: 3050, dictation: 5400, rewrite: 7350,
    compose: 5100, translate: 4990, clipboard: 3470, files: 11250, delivery: 5680
  };
  let scene, elapsed, still, lastPoint, initialPoint;
  // A destination can be a point on the stage, or a position within live text.
  function point(target, fraction = .5) {
    if (Array.isArray(target)) return target;
    const rect = find(".pointer-area").getBoundingClientRect(), inner = target.getBoundingClientRect();
    return [
      (inner.left + inner.width * fraction - rect.left) / rect.width * 100,
      (inner.top + inner.height / 2 - rect.top) / rect.height * 100
    ];
  }
  function move(path, clicks = []) {
    const next = path.findIndex(([time]) => time > elapsed);
    const [a, start, from] = path[next < 0 ? path.length - 1 : Math.max(0, next - 1)];
    let [x, y] = a === 0 && initialPoint ? initialPoint : point(start, from);
    if (next > 0) {
      const [b, end, to] = path[next];
      const [ex, ey] = point(end, to);
      const delta = smooth((elapsed - a) / (b - a));
      x += (ex - x) * delta;
      y += (ey - y) * delta;
    }
    pointer.style.left = x + "%";
    pointer.style.top = y + "%";
    toggle(pointer, "clicking", !still && clicks.some(t => elapsed >= t && elapsed < t + 440));
    lastPoint = [x, y];
    return lastPoint;
  }

  function open(article) {
    initialPoint = lastPoint;
    scene = article.dataset.id;
    screen.dataset.scene = scene;
    text(find(".letter-contact time"), article.querySelector("time").textContent);
    text(find(".request"), scene === "delivery"
      ? "Got all three previews. They look great! See you Friday at 4."
      : "Could you send three small previews by noon? Can we move Friday’s review to 4 PM?");
    toggle(find(".pref-window"), "open", scene === "dictionary");
    toggle(find(".messages"), "open", scene === "dictation" || scene === "rewrite");
    toggle(history, "in", false);
    box.hidden = true;
    find(".bundle").hidden = true;
    return lengths[scene];
  }
  function draw(ms, reduced) {
    if (!scene) return;
    elapsed = ms;
    still = reduced;
    const complete = scene === "delivery";
    const files = scene === "files";
    const editing = ["compose", "translate", "clipboard"].includes(scene);
    const dragged = complete && ms >= 1570;
    const sent = complete && ms >= 3750;
    const openingMail = complete && ms >= 1030 && !sent;
    toggle(letter, "open", scene === "brief" || (sent && ms >= 4220));
    toggle(fileWindow, "open", files || (complete && ms < 1030));
    toggle(mail, "open", editing || openingMail);
    toggle(mail, "sent", sent);
    toggle(mail, "target", openingMail && !dragged);
    const [start, listen] = voice[scene] || [0, 0];
    const result = ms >= start + listen + delivery;
    const taskTime = ms - start - listen - handoff;
    drawBar(scene, files && taskTime > 6550 ? -1 : ms - start, listen, still);
    pointer.hidden = still;
    if (scene === "brief" || sent) {
      if (sent) move([[3750, [17, 7]], [4660, [47, 51]], [5610, [81, 69]]], [3750]);
      else move([[0, [70, 16]], [1350, [82, 62]]]);
    }
    if (scene === "dictionary") {
      const saved = ms >= 2140;
      toggle(prefs, "saved", saved);
      text(word, "Luméa".slice(0, Math.max(0, Math.floor((ms - 660) / 145))));
      move([[0, [74, 28]], [820, find(".pref-field"), .18], [1450, find(".pref-field"), .18],
        [2100, find(".pref-add")], [2380, find(".pref-add")], [3010, [68, 62]]], [2140]);
    }
    if (scene === "dictation" || scene === "rewrite") {
      const edit = scene === "rewrite", written = edit || result, posted = edit && ms >= 5200;
      toggle(find(".dictated"), "appear", written && !posted);
      find(".dictated").hidden = posted || !written;
      find(".placeholder").hidden = written && !posted;
      toggle(find(".placeholder"), "typing", !written);
      text(wording, edit && result ? "麻烦你更新一下日历，谢谢！" : "你改下日历。");
      const selection = edit && !result ? smooth((ms - 720) / 680) : 0;
      wording.style.setProperty("--selected", selection * 100 + "%");
      toggle(find(".conversation"), "answered", posted);
      toggle(find(".outgoing"), "appear", posted);
      toggle(find(".reply"), "appear", posted && ms >= 5890);
      toggle(find(".link"), "selected", posted && ms >= 6800);
      if (edit) {
        move([[0, [47, 75]], [720, wording, 0], [1400, wording, 1], [4180, wording, 1],
          [5120, find(".chat-send")], [5950, find(".chat-send")], [6770, find(".link")]], [720, 5200, 6800]);
      } else {
        move([[0, [66, 61]], [700, find(".placeholder"), .1], [1100, find(".placeholder"), .1], [2300, [47, 75]]], [710]);
      }
    }
    if (editing || files || complete) {
      const subject = scene !== "compose" || result;
      const translated = subject && scene !== "compose" && (scene !== "translate" || result);
      const pasted = translated && scene !== "translate" && (scene !== "clipboard" || ms >= 2840 || still);
      toggle(mail, "writing-body", scene === "translate" && !translated);
      toggle(mail, "writing-link", scene === "clipboard" && !pasted);
      toggle(find(".subject strong"), "appear", subject);
      toggle(find(".subject"), "typing", !subject);
      toggle(find(".english"), "appear", translated);
      toggle(find(".meeting"), "appear", pasted);
      toggle(find(".attachments"), "appear", dragged);
      if (scene === "compose") move([[0, [27, 63]], [780, find(".subject strong"), 0], [1170, find(".subject strong"), 0], [1900, [57, 32]]], [810]);
      if (scene === "translate") move([[0, [57, 32]], [580, find(".english"), .02], [860, find(".english"), .02], [1540, [69, 60]]], [610]);
      if (scene === "clipboard") {
        toggle(history, "in", ms >= 410 && ms < 2760);
        const search = "meet".slice(0, Math.max(0, Math.floor((ms - 910) / 180)));
        text(query, search || "搜索剪贴板");
        text(find(".esc"), search ? "Esc 清除搜索" : "Esc 关闭");
        toggle(history, "searching", !!search);
        move([[0, [69, 60]], [540, find(".meeting"), .05], [1560, [45, 29]], [2510, find(".match")], [2770, find(".match")], [3340, [54, 60]]], [2590]);
      }
    }
    if (files || complete) {
      const count = complete ? 3 : [1600, 2350, 3550].filter(t => taskTime >= t).length;
      const ready = count === tiles.length;
      for (const [i, tile] of tiles.entries()) {
        toggle(tile, "selected", !ready && ms > 1020 + i * 255);
        toggle(tile, "saved", i < count);
      }
      text(find(".file-summary"), ready ? "已另存 3 个副本，原图保留" : count ? "已处理 " + count + " / 3" :
        ms >= 1690 ? "已选择 3 个项目" : "3 个项目");
      toggle(find(".file-summary"), "confirmed", ready);
    }
    if (files) {
      const [x, y] = move([[0, [47, 48]], [890, [5, 20]], [1730, [95, 85]], [2000, [95, 85]], [2660, [93, 86]]], [890]);
      box.hidden = ms < 890 || ms > 1780;
      if (!box.hidden) {
        box.style.width = (x - 5) + "%";
        box.style.height = (y - 20) + "%";
      }
    }
    if (complete && !sent) {
      find(".bundle").hidden = ms < 640 || dragged;
      move([[0, [93, 86]], [620, [50, 48]], [740, [50, 48]], [1150, [40, 63]], [1540, [26, 86]],
        [2360, [26, 86]], [2990, [61, 76]], [3700, find(".send")]], [630, 1570, 3720]);
    }
  }
  return { open, draw };
}

function startSite() {
  if (!("IntersectionObserver" in window) || !("ResizeObserver" in window)) return;
  // Without the layout rules the canvas would size itself from its own pixel buffer.
  if (getComputedStyle(document.querySelector(".ribbons")).position !== "absolute") return;

  const motion = window.matchMedia("(prefers-reduced-motion: reduce)");
  // Only animate navigation from a link, never scroll through the whole page on load.
  document.addEventListener("click", event => {
    if (!event.target.closest('a[href^="#"]')) return;
    document.documentElement.classList.add("link-scroll");
    requestAnimationFrame(() => document.documentElement.classList.remove("link-scroll"));
  });

  document.body.classList.add("enhanced");
  createVoiceDemo(motion);
  setupStory(motion);
}

// WebKit can run a deferred script before the stylesheet has finished loading.
const stylesheet = document.querySelector('link[rel="stylesheet"]');
if (stylesheet.sheet) startSite();
else stylesheet.addEventListener("load", startSite, { once: true });
