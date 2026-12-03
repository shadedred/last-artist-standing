// Root URL of the app ("/" normally, "/subpath/" when served under
// RAILS_RELATIVE_URL_ROOT). Set by the layout's <meta name="app-root">.
function appRoot() {
  var meta = document.querySelector('meta[name="app-root"]');
  return (meta && meta.getAttribute('content')) || '/';
}
