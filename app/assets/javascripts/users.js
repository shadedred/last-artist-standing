// Converted from users.coffee (behaviour preserved).
(function() {
  this.onModalHideCleanSignup = function(hide_event) {
    console.log("session event:", hide_event);
    return $.getScript(appRoot() + 'users/new');
  };

  $(document).on("turbolinks:load", function() {
    return $('#login-modal').on('hide.bs.modal', onModalHideCleanSignup);
  });
}).call(this);
