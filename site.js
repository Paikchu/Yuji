(() => {
  if (!("IntersectionObserver" in window)) return;

  const motion = window.matchMedia("(prefers-reduced-motion: reduce)");
  const chapters = [...document.querySelectorAll(".chapter")];
  const links = [...document.querySelectorAll(".index-links a")];
  const players = new Map();

  // Each example has three readable frames. Leaving the viewport preserves its place.
  function createPlayer(demo) {
    const button = demo.querySelector(".demo-control");
    const label = button.querySelector("span");
    const icon = button.querySelector("use");
    const name = demo.getAttribute("aria-label");
    const durations = [1700, Number(demo.dataset.hold ?? 1950)];
    let step = 0;
    let visible = false;
    let timer = null;
    let deadline = 0;
    let remaining = durations[0];

    function pause() {
      if (timer !== null) {
        clearTimeout(timer);
        remaining = Math.max(0, deadline - performance.now());
        timer = null;
      }
      demo.removeAttribute("data-playing");
    }

    function render() {
      demo.dataset.step = String(step);
      const action = step === 2 ? "重播" : "查看结果";
      label.textContent = action;
      icon.setAttribute("href", step === 2 ? "#i-replay" : "#i-end");
      button.setAttribute("aria-label", action + " · " + name);
    }

    function play() {
      if (timer !== null || step === 2 || !visible || document.hidden || motion.matches) return;
      demo.setAttribute("data-playing", "");
      deadline = performance.now() + remaining;
      timer = setTimeout(() => {
        timer = null;
        step += 1;
        remaining = durations[step] ?? 0;
        render();
        if (step === 2) demo.removeAttribute("data-playing");
        else play();
      }, remaining);
    }

    function configure() {
      pause();
      step = motion.matches ? 2 : 0;
      remaining = durations[step] ?? 0;
      button.hidden = motion.matches;
      render();
      play();
    }

    button.addEventListener("click", () => {
      pause();
      step = step === 2 ? 0 : 2;
      remaining = durations[step] ?? 0;
      render();
      play();
    });

    configure();
    return {
      setVisible(value) { visible = value; if (visible) play(); else pause(); },
      syncTab() { if (document.hidden) pause(); else play(); },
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
  document.body.classList.add("enhanced");
  document.addEventListener("visibilitychange", () => players.forEach(player => player.syncTab()));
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
