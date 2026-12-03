// Converted from sessions.coffee (behaviour preserved).
(function() {
  this.onModalHideCleanLogin = function(hide_event) {
    console.log("login event:", hide_event);
    return $.getScript(appRoot() + 'login');
  };

  $(document).on("turbolinks:load", function() {
    return $('#login-modal').on('hide.bs.modal', onModalHideCleanLogin);
  });
}).call(this);
