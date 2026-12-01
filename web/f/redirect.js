// Forward /f/#<token> to /share/#<token> (same origin, relative so it also works under a sub-path).
(function () {
  var target = new URL("../share/", location.href);
  target.hash = location.hash;
  location.replace(target.href);
})();
