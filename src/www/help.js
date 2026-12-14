// DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos. MIT licence.
// The help pages: the colour theme and language of the dashboard, the version, search, contents and printing.
(function () {
  const $ = id => document.getElementById(id);
  let t = "system", lang = null;
  try { t = localStorage.getItem("dpw-theme") || "system"; lang = localStorage.getItem("dpw-lang"); } catch (e) {}
  if (t !== "system") document.documentElement.setAttribute("data-theme", t);
  // opened from the dashboard in another language: go to the help in that language
  const page = { en: "help.html", de: "help.de.html", fr: "help.fr.html", it: "help.it.html", es: "help.es.html", el: "help.el.html" };
  const here = location.pathname.split("/").pop() || "help.html";
  if (lang && page[lang] && page[lang] !== here && here === "help.html" && !/[?&]stay/.test(location.search) &&
      [...$("lang").options].some(o => o.value === page[lang])) {
    location.replace(page[lang] + location.hash);
    return;
  }
  $("lang").onchange = () => {
    const l = Object.keys(page).find(k => page[k] === $("lang").value);
    try { localStorage.setItem("dpw-lang", l); } catch (e) {}
    location.href = $("lang").value + (l === "en" ? "?stay" : "") + location.hash;
  };
  $("print").onclick = () => window.print();
  $("menu").onclick = () => $("side").classList.toggle("open");
  fetch("version.json", { cache: "no-store" }).then(r => r.json()).then(v => {
    $("ver").textContent += ", " + v.version;
  }).catch(() => {});
  // search: shows only the sections that contain every word typed, and marks the words
  const secs = [...document.querySelectorAll(".sec")];
  const plain = secs.map(s => s.innerHTML);
  const links = [...document.querySelectorAll("#toc a")];
  const esc = s => s.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  $("q").addEventListener("input", () => {
    const words = $("q").value.trim().toLowerCase().split(/\s+/).filter(w => w.length > 1);
    let shown = 0;
    secs.forEach((s, k) => {
      s.innerHTML = plain[k];
      const hit = !words.length || words.every(w => s.textContent.toLowerCase().includes(w));
      s.classList.toggle("hidden", !hit);
      const li = links.find(a => a.getAttribute("href") === "#" + s.id);
      if (li) li.parentElement.classList.toggle("hidden", !hit);
      if (hit) shown++;
      if (hit && words.length) {
        const re = new RegExp("(" + words.map(esc).join("|") + ")", "gi"), has = new RegExp(words.map(esc).join("|"), "i");
        const walk = document.createTreeWalker(s, NodeFilter.SHOW_TEXT);
        const nodes = []; let n;
        while ((n = walk.nextNode())) if (has.test(n.nodeValue) && !n.parentElement.closest("pre")) nodes.push(n);
        nodes.forEach(node => {
          const span = document.createElement("span");
          span.innerHTML = node.nodeValue.replace(/[&<>]/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;" }[c])).replace(re, "<mark>$1</mark>");
          node.replaceWith(span);
        });
      }
    });
    $("empty").style.display = shown ? "none" : "block";
  });
  // the contents show where you are
  const io = new IntersectionObserver(es => es.forEach(e => {
    if (e.isIntersecting) links.forEach(a => a.classList.toggle("on", a.getAttribute("href") === "#" + e.target.id));
  }), { rootMargin: "0px 0px -70% 0px" });
  secs.forEach(s => io.observe(s));
  document.querySelectorAll("#toc a").forEach(a => a.addEventListener("click", () => $("side").classList.remove("open")));
})();
