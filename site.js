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
        <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M8 8l8 8M16 8l-8 8"/></svg>
      </button>
      <span class="task-saved" hidden aria-hidden="true">
        <svg viewBox="0 0 24 24"><path d="M7 12l3.5 3.5 6.5-7"/></svg>
      </span>
      <span class="task-copy">
        <span class="task-heading"><span class="task-title"></span><span class="task-counter"></span></span>
        <span class="task-detail"></span>
      </span>
      <span class="task-ring" role="progressbar" aria-label="执行进度">
        <svg viewBox="0 0 44 44" aria-hidden="true">
          <circle cx="22" cy="22" r="20.25" stroke="white" stroke-opacity=".15"/>
          <circle cx="22" cy="22" r="20.25" class="task-arc" stroke-linecap="round"/>
        </svg>
        <span class="task-percent"></span>
      </span>
    </div>`;
  host.append(panel);
  const get = name => panel.querySelector(".task-" + name);
  const cancel = get("cancel"), saved = get("saved"), title = get("title");
  const counter = get("counter"), detail = get("detail"), ring = get("ring");
  const arc = get("arc"), percent = get("percent");
  const circumference = 2 * Math.PI * 20.25;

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

  // track(files) reports completed images in thousandths. Only a saved file reaches 100%.
  const stages = [
    [0,    "生成脚本", "1/5 轮", "3 个文件", null],
    [1350, "文件处理", "", "合并 3 个文件", null],
    [1850, "文件处理", "", "合并 3 个文件", .333],
    [2480, "文件处理", "", "合并 3 个文件", .666],
    [3110, "文件处理", "", "合并 3 个文件", .99],
    [3350, "核对结果", "", "合并 3 个文件", .99],
    [4200, "文件处理", "1.2 MB", "01 - 处理后.png", 1]
  ];
  // The longer Finder walkthrough includes one failed validation and retry.
  const retryStages = [
    stages[0],
    [1350, "修正脚本", "2/5 轮", "3 个文件", null],
    ...stages.slice(1).map(([start, ...rest]) => [start + 1350, ...rest])
  ];
  const fileStages = host.closest("#files") ? retryStages : stages;
  // An existing file skill can start immediately, without generating another script.
  const savedSkill = [
    [0,    "压缩图片", "", "照片.png", null],
    [480,  "压缩图片", "", "照片.png", .35],
    [980,  "压缩图片", "", "照片.png", .76],
    [1410, "核对结果", "", "照片.png", .99],
    [2100, "压缩图片", "142 KB", "照片 - 处理后.jpg", 1]
  ];
  let previousStage, previousOpen, previousAngle;
  return (ms, reduced = false, mode) => {
    if (panel.hidden !== (ms < 0)) panel.hidden = ms < 0;
    if (ms < 0) return;
    const open = reduced ? 1 : opening(ms / 230);
    if (open !== previousOpen) {
      panel.style.setProperty("--task-open", open);
      previousOpen = open;
    }
    const stage = (mode === "skills" ? savedSkill : fileStages).findLast(([start]) => ms >= start);
    const [, name, count, info, fraction] = stage;
    if (stage !== previousStage) {
      title.textContent = name;
      counter.textContent = count;
      counter.hidden = !count;
      detail.textContent = info;
      cancel.hidden = fraction === 1;
      saved.hidden = fraction !== 1;
      const length = (fraction ?? .28) * circumference;
      arc.setAttribute("stroke-dasharray", length + " " + circumference);
      percent.textContent = fraction === null ? "" : Math.round(100 * fraction) + "%";
      if (fraction === null) ring.removeAttribute("aria-valuenow");
      else ring.setAttribute("aria-valuenow", Math.round(100 * fraction));
      previousStage = stage;
    }
    // FileProgressRing samples the indeterminate arc at 30 Hz and turns 300 degrees per second.
    const angle = fraction === null && !reduced ? Math.floor(ms * .03) * 10 : -90;
    if (angle !== previousAngle) {
      arc.setAttribute("transform", "rotate(" + angle + " 22 22)");
      previousAngle = angle;
    }
  };
}

// Geometry is in macOS points. Overlay.swift uses a fixed 28 pt height and a
// 44 pt meter. Only the audio input and the duration of the work are simulated.
const clamp = x => Math.max(0, Math.min(1, x));
function smooth(t) {
  const u = clamp(t);
  return u * u * (3 - 2 * u);
}

const voiceModes = {
  dictation: { color: "#75edc4", icon: "mic", width: 134 },
  translate: { color: "#8ac7ff", icon: "language", width: 134 },
  rewrite: { color: "#ffc47d", icon: "edit", width: 134 },
  files: { color: "#ffc47d", label: "3 个文件", width: 160 },
  skills: { color: "#ffc47d", label: "照片.png", width: 164 }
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
const arrival = delivery + 320;

function createBar(host, withTasks = false) {
  const task = withTasks ? createTaskPanel(host) : null;
  const bar = document.createElement("div");
  bar.className = "voice-bar";
  bar.innerHTML = `
    <svg class="meter" aria-hidden="true">
      <g fill="currentColor">${'<rect rx="1"/>'.repeat(13)}</g>
      <use class="mode-icon" width="20" height="20" x="31" y="4" fill="white"/>
      <path class="arrow" fill="none" stroke-linecap="round" stroke-linejoin="round"/>
    </svg>
    <span class="bar-label"></span>
    <button type="button" class="cancel-input" aria-label="取消本次演示" title="取消">
      <svg viewBox="0 0 20 20" aria-hidden="true"><path d="M6.5 6.5l7 7m-7 0 7-7"/></svg>
    </button>
    <button type="button" class="finish-input" aria-label="结束录音演示" title="完成">
      <svg viewBox="0 0 20 20" aria-hidden="true"><path d="M5.5 10l3 3 6-6"/></svg>
    </button>`;
  host.append(bar);
  const meter = bar.querySelector(".meter");
  const columns = [...meter.querySelectorAll("rect")];
  const icon = bar.querySelector(".mode-icon");
  const arrow = bar.querySelector(".arrow");
  const finish = bar.querySelector(".finish-input");
  const cancel = bar.querySelector(".cancel-input");
  const label = bar.querySelector(".bar-label");
  let mode;

  function setMode(next) {
    mode = next;
    const { width, color, icon: symbol, label: text } = mode;
    host.style.setProperty("--source-width", width);
    bar.style.setProperty("--tint", color);
    meter.setAttribute("viewBox", `0 0 ${width} 28`);
    if (symbol) icon.setAttribute("href", "#voice-" + symbol);
    else icon.removeAttribute("href");
    label.textContent = text || "";
  }

  // Relative to the end of speech. The check stays fixed as the left edge moves.
  function draw(name, elapsed, listen, reduced = false) {
    const next = voiceModes[name];
    if (next && mode !== next) setMode(next);
    const file = name === "files" || name === "skills";
    const t = elapsed - listen;
    const taskTime = file ? t - handoff : -1;
    task?.(taskTime, reduced, name);
    const end = file ? handoff : arrival + 330;
    bar.hidden = !next || elapsed < 0 || t >= end + 100;
    if (bar.hidden) return;
    const remaining = reduced ? 0 : (1 - clamp(elapsed / 160)) ** 3;
    const merge = smooth(t / 240);
    const fold = smooth(t / 170);
    const shaft = smooth((t - 105) / 160);
    const land = file ? 0 : smooth((t - delivery) / 320);
    const pop = reduced ? 0 : Math.sin(Math.PI * clamp((t - arrival) / 240)) ** 2;
    const stage = .55 * smooth((t - 210) / 240) + .10 * smooth((t - 510) / 240)
      + .35 * smooth((t - 940) / 240);
    const left = file ? 0 : 62 * stage * (1 - land) + 106 * land;
    bar.style.setProperty("--left", left);
    bar.style.opacity = (1 - .75 * remaining) * (1 - clamp((t - end) / 100));
    bar.style.transform = remaining ? `translateY(${remaining * 10.71}%) scaleX(${1 - .06 * remaining})` : "";
    cancel.hidden = !file && t >= 0;
    finish.disabled = t >= 0;
    finish.hidden = file && merge >= .25;
    finish.style.opacity = file ? clamp(1 - 4 * merge) : 1;
    finish.style.setProperty("--scale", 1 + .18 * pop);
    icon.style.opacity = 1 - fold;
    icon.setAttribute("transform", `translate(${41 - 18 * fold} 14) scale(${1 - .65 * fold}) translate(-41 -14)`);
    const journey = !file && t >= 0;
    arrow.style.opacity = journey ? smooth((96 - left) / 13) : 0;
    if (journey) {
      const tip = left + 17.5 + 3.5 * fold, tail = left + 10.5 + 4.5 * fold;
      const reach = 3.5 + 2.5 * fold, gap = 3.5 * (1 - fold);
      arrow.setAttribute("d", `M${tail} ${14 - reach}L${tip} ${14 + gap}M${tail} ${14 + reach}L${tip} ${14 - gap}M${tip} 14h${-14 * shaft}`);
      arrow.setAttribute("stroke-width", 1.7 + .9 * merge);
      arrow.style.stroke = `color-mix(in srgb, currentColor ${100 * merge}%, white)`;
      bar.style.setProperty("--cross", .13 * (1 - merge));
    } else bar.style.setProperty("--cross", 0);

    const levels = speech[Math.floor(Math.min(elapsed, listen) * .06) % speech.length];
    const live = file ? 1 - merge ** 2 : 1 - merge;
    const spread = smooth((t - 60) / 240);
    columns.forEach((column, i) => {
      const offset = i - 6;
      const distance = Math.abs(offset);
      const pulse = .5 + .5 * Math.cos(t * .0056 - (file ? offset : i) * 1.15);
      const opacity = Math.min(1, .74 + levels[i] - .045 * distance);
      let x = mode.width - 53 + offset * 3.5, width = 2, alpha = opacity;
      if (journey) {
        x = 102 - (12 - i) * (3.5 + (67 / 12 - 3.5) * spread);
        alpha = smooth((x - left - 22) / 10) * (opacity * live + merge * (.32 + .42 * pulse));
      } else if (file) {
        x += (1 - live) * 11.5 + offset * Math.max(0, 1 - live * 3) * 1.5;
        if (distance <= 1) {
          width += (1 - live) * (1 + .8 * pulse);
          alpha = live * opacity + (1 - live) * (.38 + .62 * pulse);
        } else alpha *= clamp(live * 7 - distance);
      }
      const height = width + levels[i] * 16 * live;
      column.setAttribute("x", x - width / 2);
      column.setAttribute("y", 14 - height / 2);
      column.setAttribute("width", width);
      column.setAttribute("height", height);
      column.setAttribute("rx", width / 2);
      column.style.opacity = alpha;
    });
  }
  return draw;
}

function setupClipboard(demo, selectStep) {
  const modes = demo.closest(".chapter").querySelector(".clip-modes");
  const scene = demo.querySelector(".scene-clipboard");
  const description = demo.querySelector(".demo-description");
  const pasteDescription = description.textContent;
  modes.hidden = false;
  modes.addEventListener("click", event => {
    const button = event.target.closest("[data-clip-mode]");
    if (!button) return;
    const copy = button.dataset.clipMode === "copy";
    for (const mode of modes.querySelectorAll("button")) {
      mode.setAttribute("aria-pressed", String(mode === button));
    }
    scene.toggleAttribute("data-copy", copy);
    scene.querySelector(".clip-return").textContent = copy ? "↵ 复制" : "↵ 粘贴";
    demo.querySelector(".s2 span").textContent = copy ? "回车复制" : "回车粘贴";
    description.textContent = copy
      ? "没有可编辑的光标或选区时，搜索「西岸」，按回车只会把「西岸美术馆」复制到剪贴板。"
      : pasteDescription;
    selectStep(1);
  });
}

function setupModels(demo) {
  const filters = demo.querySelector(".model-filters");
  const list = demo.querySelector(".model-list");
  const feedback = demo.querySelector(".model-feedback");
  const count = demo.querySelector(".model-count");
  const presets = [...list.children];
  filters.hidden = false;
  for (const filter of filters.children) {
    filter.addEventListener("click", () => {
      for (const item of filters.children) item.setAttribute("aria-pressed", item === filter);
      const key = filter.dataset.filter;
      for (const preset of presets) {
        preset.hidden = key !== "all" && !preset.dataset.group.split(" ").includes(key);
      }
      list.scrollTop = 0;
      const selected = list.querySelector('li:not([hidden]) [aria-pressed="true"]')?.parentElement;
      if (selected) list.scrollTop = Math.max(0, selected.offsetTop + selected.offsetHeight - list.clientHeight);
      count.textContent = presets.filter(item => !item.hidden).length + " 款预设";
      feedback.textContent = filter.textContent + "，" + count.textContent;
    });
  }
  for (const preset of presets) {
    const button = preset.querySelector("button");
    const name = preset.querySelector(".model-name").textContent;
    button.disabled = false;
    button.setAttribute("aria-label", "选用 " + name);
    button.addEventListener("click", () => {
      for (const option of list.querySelectorAll("button")) {
        option.setAttribute("aria-pressed", option === button);
        option.textContent = option === button ? "已选中" : "选用";
      }
      feedback.textContent = "已选中 " + name + "，演示不会下载模型。";
    });
  }
}

// One clock per demo: seeking, pausing, tab changes and off-screen time all share
// the same playhead. With reduced motion the buttons select still frames.
function playback(element, controls, motion, duration, render, onEnd) {
  const toggle = document.createElement("button");
  toggle.className = "playback";
  toggle.type = "button";
  toggle.innerHTML = '<svg class="icon" aria-hidden="true"><use/></svg>';
  controls.append(toggle);

  let position = 0, visible = false, paused = false, last, frame;
  const running = () => visible && !paused && !document.hidden && !motion.matches && position < duration;
  function tick(now) {
    position = Math.min(duration, position + (last ? Math.min(100, now - last) : 0));
    last = now;
    render(position);
    if (position < duration) frame = requestAnimationFrame(tick);
    else if (!onEnd?.()) sync();
  }

  function sync() {
    cancelAnimationFrame(frame);
    last = 0;
    const done = position >= duration;
    const icon = done ? "replay" : paused ? "play" : "pause";
    const title = done ? "重新播放" : paused ? "继续播放" : "暂停演示";
    toggle.hidden = motion.matches;
    toggle.title = title;
    toggle.setAttribute("aria-label", title);
    toggle.querySelector("use").setAttribute("href", "#i-" + icon);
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

  toggle.addEventListener("click", () => {
    if (position === duration) seek(0);
    else seek(position, !paused);
  });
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
    const ready = still || ms >= result;
    show.toggleAttribute("data-result", ready && !stopped);
    const idle = !stopped && (still || ms === duration);
    clip.hidden = name !== "clipboard" || (ready && !idle);
    const file = name === "files" || name === "skills";
    const time = stopped ? -1 : idle ? (file ? result : 1050) : ms;
    drawBar(name, time, listen, still);
    if (host.inert !== (still || stopped)) host.inert = still || stopped;
  }
  const seek = playback(show, controls, motion, 1, render, () => {
    if (automatic && index < modes.length - 1) {
      select(index + 1);
      return true;
    }
    if (automatic) {
      select(0, true);
      return true;
    }
    return false;
  });

  function select(i, rest = false) {
    index = i;
    name = examples[i].dataset.name;
    show.dataset.mode = name;
    listen = name === "dictation" ? 3300 : 2600;
    result = name === "files" ? listen + handoff + 4200
      : name === "skills" ? listen + handoff + 2100
      : name === "clipboard" ? 2500 : listen + delivery;
    duration = result + (["skills", "files"].includes(name) ? 3000 : 2500);
    cancelled.hidden = true;
    stopped = false;
    choices.style.setProperty("--mode", i);
    modes.forEach((button, j) => {
      button.setAttribute("aria-pressed", String(j === i));
      examples[j].toggleAttribute("data-active", j === i);
      examples[j].inert = i !== j;
      examples[j].setAttribute("aria-hidden", String(j !== i));
    });
    seek(rest ? duration : 0, false, duration);
  }
  modes.forEach((button, i) => {
    examples[i].hidden = false;
    button.addEventListener("click", () => {
      automatic = false;
      select(i);
    });
  });
  show.addEventListener("click", event => {
    if (event.target.closest(".finish-input")) {
      automatic = false;
      seek(listen);
    } else if (event.target.closest(".cancel-input, .task-cancel")) {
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

function createChapter(chapter, motion) {
  const demo = chapter.querySelector(".demo");
  const name = chapter.id;
  const title = demo.querySelector(".pref-bar");
  if (title) {
    const sidebar = document.getElementById("settings-navigation").content.cloneNode(true);
    sidebar.querySelector('[data-pane="' + name + '"]').classList.add("current");
    title.after(sidebar);
  }
  if (name === "models") return setupModels(demo);
  const controls = demo.querySelector(".step-list");
  const steps = [...controls.querySelectorAll(".step")];
  const lengths = demo.dataset.durations.split(",").map(Number);
  const starts = [0, lengths[0], lengths[0] + lengths[1]];
  const duration = starts[2] + lengths[2];
  const host = demo.querySelector(".bar-host");
  const bar = host && createBar(host, name === "files");
  const listen = name === "files" ? lengths[0] - handoff : lengths[0];
  let step, cancelled = false;
  const seek = playback(demo, controls, motion, duration, ms => {
    if (ms === 0) cancelled = false;
    demo.toggleAttribute("data-cancelled", cancelled);
    const next = cancelled ? 0 : ms < starts[1] ? 0 : ms < starts[2] ? 1 : 2;
    if (step !== next) {
      step = next;
      demo.dataset.step = step;
      steps.forEach((button, i) => button.setAttribute("aria-pressed", String(i === step)));
    }
    const progress = (motion.matches || cancelled) ? 1 : (ms - starts[step]) / lengths[step];
    steps[step].style.setProperty("--fraction", clamp(progress));
    if (bar) {
      const time = cancelled ? -1 : ms;
      bar(name, time, listen, motion.matches);
      const inactive = motion.matches || cancelled || ms === duration;
      if (host.inert !== inactive) host.inert = inactive;
    }
  });
  function selectStep(i) {
    cancelled = false;
    // Show the full selected state when the visitor pauses on an individual step.
    const offset = [Math.min(1100, lengths[0] * .6), name === "files" ? lengths[1] - 1650 : lengths[1] * .5, 1050][i];
    seek(starts[i] + offset, true);
  }
  steps.forEach((button, i) => button.addEventListener("click", () => selectStep(i)));
  host?.addEventListener("click", event => {
    if (event.target.closest(".finish-input")) seek(listen);
    else if (event.target.closest(".cancel-input, .task-cancel")) {
      cancelled = true;
      seek(duration);
    }
  });
  if (name === "clipboard") setupClipboard(demo, selectStep);
  if (name === "files") {
    document.querySelector('.lines a[href="#files"]').addEventListener("click", () => selectStep(2));
    document.querySelector(".version-note").addEventListener("click", () => {
      if (!motion.matches) seek(0);
    });
  }
  function reset() {
    if (motion.matches) selectStep(name === "clipboard" ? 1 : name === "skills" ? 0 : 2);
    else seek(0);
  }
  reset();
  motion.addEventListener("change", reset);
}

function startSite() {
  if (!("IntersectionObserver" in window) || !("ResizeObserver" in window)) return;
  // Without the layout rules the canvas would size itself from its own pixel buffer.
  if (getComputedStyle(document.querySelector(".ribbons")).position !== "absolute") return;

  const motion = window.matchMedia("(prefers-reduced-motion: reduce)");
  const chapters = [...document.querySelectorAll(".chapter")];
  const links = [...document.querySelectorAll(".index-links a")];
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

  for (const chapter of chapters) createChapter(chapter, motion);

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
}

// WebKit can run a deferred script before the stylesheet has finished loading.
const stylesheet = document.querySelector('link[rel="stylesheet"]');
if (stylesheet.sheet) startSite();
else stylesheet.addEventListener("load", startSite, { once: true });
