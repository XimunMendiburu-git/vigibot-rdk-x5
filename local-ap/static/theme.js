(() => {
  const c = document.getElementById("fx");
  if (!c) return;
  const ctx = c.getContext("2d");
  const dots = [];
  const resize = () => {
    c.width = innerWidth;
    c.height = innerHeight;
  };
  resize();
  addEventListener("resize", resize);
  const n = Math.min(70, Math.floor((innerWidth * innerHeight) / 18000));
  for (let i = 0; i < n; i++) {
    dots.push({
      x: Math.random() * innerWidth,
      y: Math.random() * innerHeight,
      z: 0.3 + Math.random() * 1.2,
      v: 0.15 + Math.random() * 0.45,
    });
  }
  const tick = () => {
    ctx.clearRect(0, 0, c.width, c.height);
    ctx.fillStyle = "rgba(77,226,255,0.55)";
    dots.forEach((p) => {
      p.y -= p.v * p.z;
      if (p.y < -4) {
        p.y = c.height + 4;
        p.x = Math.random() * c.width;
      }
      ctx.globalAlpha = 0.25 + p.z * 0.4;
      ctx.beginPath();
      ctx.arc(p.x, p.y, p.z, 0, Math.PI * 2);
      ctx.fill();
    });
    ctx.globalAlpha = 1;
    requestAnimationFrame(tick);
  };
  tick();

  const clock = document.getElementById("clock");
  if (clock) {
    const pad = (n) => String(n).padStart(2, "0");
    const beat = () => {
      const d = new Date();
      clock.textContent = `${pad(d.getHours())}:${pad(d.getMinutes())}:${pad(d.getSeconds())}  ·  portail local`;
    };
    beat();
    setInterval(beat, 1000);
  }
})();

function drawGauge(canvas, value, max, color) {
  if (!canvas) return;
  const ctx = canvas.getContext("2d");
  const w = canvas.width;
  const h = canvas.height;
  const r = w * 0.36;
  const x = w / 2;
  const y = h / 2 + 8;
  const t = Math.max(0, Math.min(1, value / max));
  ctx.clearRect(0, 0, w, h);
  ctx.lineWidth = 12;
  ctx.strokeStyle = "rgba(77,163,255,0.15)";
  ctx.beginPath();
  ctx.arc(x, y, r, Math.PI * 0.85, Math.PI * 2.15);
  ctx.stroke();
  ctx.strokeStyle = color;
  ctx.shadowColor = color;
  ctx.shadowBlur = 12;
  ctx.beginPath();
  ctx.arc(x, y, r, Math.PI * 0.85, Math.PI * 0.85 + Math.PI * 1.3 * t);
  ctx.stroke();
  ctx.shadowBlur = 0;
}
