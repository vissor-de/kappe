// kappe.pro: theme switch, mobile menu, and scaling the product shots. No libraries.
(function () {
  "use strict";
  var root = document.documentElement;

  // Theme: "system" follows prefers-color-scheme; "light" or "dark" is saved and wins (see the inline
  // script in <head>, which applies the saved choice before the first paint).
  function savedTheme() {
    try {
      var t = localStorage.getItem("theme");
      return t === "light" || t === "dark" ? t : "system";
    } catch (e) {
      return "system";
    }
  }

  function applyTheme(choice) {
    if (choice === "system") {
      delete root.dataset.theme;
    } else {
      root.dataset.theme = choice;
    }
    try {
      if (choice === "system") localStorage.removeItem("theme");
      else localStorage.setItem("theme", choice);
    } catch (e) { /* private mode: the choice lasts for this page only */ }
    document.querySelectorAll("[data-theme-choice]").forEach(function (button) {
      button.setAttribute("aria-pressed", String(button.dataset.themeChoice === choice));
    });
  }

  // Product shots: each .fit holds real-size markup in .stage; scale it to the box's width.
  // --fx/--fy/--fw (CSS) name the part of the stage that is shown.
  function fit(box) {
    var stage = box.firstElementChild;
    if (!stage) return;
    var style = getComputedStyle(box);
    var fw = parseFloat(style.getPropertyValue("--fw")) || 1;
    var fx = parseFloat(style.getPropertyValue("--fx")) || 0;
    var fy = parseFloat(style.getPropertyValue("--fy")) || 0;
    var scale = box.clientWidth / fw;
    stage.style.transform = "scale(" + scale + ") translate(" + -fx + "px, " + -fy + "px)";
    box.classList.add("is-fit");
  }

  function setUpFits() {
    var boxes = document.querySelectorAll(".fit");
    boxes.forEach(fit);
    if ("ResizeObserver" in window) {
      var observer = new ResizeObserver(function (entries) {
        entries.forEach(function (entry) { fit(entry.target); });
      });
      boxes.forEach(function (box) { observer.observe(box); });
    } else {
      window.addEventListener("resize", function () { boxes.forEach(fit); });
    }
  }

  // Mobile menu
  function setUpMenu() {
    var button = document.querySelector(".menu-button");
    var menu = document.getElementById("menu");
    if (!button || !menu) return;

    function setOpen(open) {
      button.setAttribute("aria-expanded", String(open));
      menu.hidden = !open;
    }

    button.addEventListener("click", function () {
      setOpen(menu.hidden);
    });
    menu.addEventListener("click", function (event) {
      if (event.target.closest("a")) setOpen(false);
    });
    document.addEventListener("keydown", function (event) {
      if (event.key === "Escape" && !menu.hidden) {
        setOpen(false);
        button.focus();
      }
    });
    document.addEventListener("click", function (event) {
      if (!menu.hidden && !event.target.closest(".site-header")) setOpen(false);
    });
    window.matchMedia("(min-width: 920px)").addEventListener("change", function (query) {
      if (query.matches) setOpen(false);
    });
  }

  function start() {
    applyTheme(savedTheme());
    document.querySelectorAll("[data-theme-choice]").forEach(function (button) {
      button.addEventListener("click", function () { applyTheme(button.dataset.themeChoice); });
    });
    setUpFits();
    setUpMenu();
  }

  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", start);
  } else {
    start();
  }
})();
