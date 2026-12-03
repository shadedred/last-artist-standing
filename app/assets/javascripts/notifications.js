// Converted from notifications.js.coffee (behaviour preserved).
(function() {
  function Notifications() {
    this.handleClick = this.handleClick.bind(this);
    this.handleSuccess = this.handleSuccess.bind(this);
    this.notifications = $("[data-behavior='notifications']");
    if (this.notifications.length > 0) {
      this.setup();
    }
  }

  Notifications.prototype.setup = function() {
    return $.ajax({
      url: appRoot() + "notifications.json",
      dataType: "JSON",
      method: "GET",
      success: this.handleSuccess
    });
  };

  Notifications.prototype.handleClick = function(e) {
    return $.ajax({
      url: appRoot() + "notifications/mark_as_read",
      dataType: "JSON",
      method: "POST",
      success: function() {
        $("[data-behavior='unread-count']").text(0);
        $("[data-behavior='unread-count']").css('display', 'none');
        return $("[data-behavior='notifications-link']").off("click");
      }
    });
  };

  Notifications.prototype.handleSuccess = function(data) {
    console.log(data);
    var items = $.map(data, function(notification) {
      return $(document.createElement("a")).attr("href", notification.url).text(notification.body);
    });
    items.push("<a href='" + appRoot() + "notifications'>View All Notifications</a>");
    if (items.length > 1) {
      $("[data-behavior='unread-count']").text(items.length - 1);
      $("[data-behavior='notification-items']").html(items);
      return $("[data-behavior='notifications-link']").on("click", this.handleClick);
    }
  };

  // Bind directly rather than inside a jQuery ready callback: since jQuery 3 the
  // ready callbacks run asynchronously and can run after window "load" has
  // already fired, in which case the load handler would never run.
  $(window).on('load', function() {
    return new Notifications();
  });
}).call(this);
