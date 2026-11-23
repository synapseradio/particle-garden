# Pub/sub container for the two pieces of state that cross module boundaries on
# the Nim side: live_input's currentInput and sim_config's worldCouplings.
# Notifications coalesce on a microtask in JS and flush synchronously natively.

type
  SubscriptionId* = distinct int

  ## Callback that receives the new value and returns a cleanup function (or
  ## nil), called before the next notification or on unsubscribe.
  Observer*[T] = proc(value: T): proc()

  Subscription[T] = object
    id: SubscriptionId
    fn: Observer[T]
    cleanup: proc()

  Observable*[T] = ref object
    value: T
    subscriptions: seq[Subscription[T]]
    nextId: int
    pendingNotify: bool
    notifying: bool

proc `==`*(lhs, rhs: SubscriptionId): bool {.borrow.}

var pendingNotifications: seq[proc()]

when defined(js):
  proc queueMicrotask(fn: proc()) {.importjs: "queueMicrotask(#)".}

proc flushPending() =
  let toFlush = pendingNotifications
  pendingNotifications = @[]

  for notify in toFlush:
    notify()

proc scheduleNotification(fn: proc()) =
  pendingNotifications.add(fn)

  when defined(js):
    if pendingNotifications.len == 1:
      queueMicrotask(flushPending)
  else:
    flushPending()

proc newObservable*[T](initial: T): Observable[T] =
  Observable[T](
    value: initial,
    subscriptions: @[],
    nextId: 0,
    pendingNotify: false,
    notifying: false
  )

proc get*[T](obs: Observable[T]): T {.inline.} =
  obs.value

proc doNotify[T](obs: Observable[T]) =
  if obs.notifying:
    return

  obs.notifying = true
  obs.pendingNotify = false

  try:
    for idx in 0 ..< obs.subscriptions.len:
      if not obs.subscriptions[idx].cleanup.isNil:
        obs.subscriptions[idx].cleanup()
        obs.subscriptions[idx].cleanup = nil

      let newCleanup = obs.subscriptions[idx].fn(obs.value)
      obs.subscriptions[idx].cleanup = newCleanup
  finally:
    obs.notifying = false

proc set*[T](obs: Observable[T], newValue: T) =
  ## Notifications are batched: observers see only the final value of a burst.
  obs.value = newValue

  if not obs.pendingNotify:
    obs.pendingNotify = true
    let obsRef = obs
    scheduleNotification(proc() = doNotify(obsRef))

proc subscribe[T](obs: Observable[T], fn: Observer[T]): SubscriptionId =
  ## The observer is called immediately with the current value, then on change.
  let id = SubscriptionId(obs.nextId)
  obs.nextId += 1

  var sub = Subscription[T](id: id, fn: fn, cleanup: nil)

  sub.cleanup = fn(obs.value)

  obs.subscriptions.add(sub)
  result = id

proc subscribeSimple*[T](obs: Observable[T], fn: proc(value: T)) =
  discard obs.subscribe(proc(value: T): proc() =
    fn(value)
    nil
  )

