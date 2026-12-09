# office light

Motion-driven light automation for the office. Migrated from the Node-RED flow
of the same name ([ADR 0025](https://github.com/tyriis/home-ops/blob/main/docs/decisions/0025-deprecate-and-remove-node-red.md)).

## Entity and lock design

Earlier iterations had a few corner cases, therefore the automation uses a lock
from `locking-service` to prevent unwanted state transitions. The idea is to
block any state transition while the lock is active, and to refresh the lock
duration on a motion event.

### entities

This table lists all involved entities and the system they belong to:

| system          | entity                                                  |
| --------------- | ------------------------------------------------------- |
| home-assistant  | binary_sensor.mijia_motion_basement_stairs_up_occupancy |
| home-assistant  | binary_sensor.switch_office_touchpad                    |
| home-assistant  | group.motion_office                                     |
| home-assistant  | light.office                                            |
| locking-service | office_light_on                                         |

### system-states

This table lists all system states:

| state | light | time        |
| ----- | ----- | ----------- |
| 000   | off   | 00:00-06:00 |
| 001   | off   | 06:00-08:00 |
| 010   | off   | 08:00-22:00 |
| 011   | off   | 22:00-00:00 |
| 100   | on    | 00:00-06:00 |
| 101   | on    | 06:00-08:00 |
| 110   | on    | 08:00-22:00 |
| 111   | on    | 22:00-00:00 |

The following yaml explains how the node encodes the state:

```yaml
state-encoding: |
  x     -> 1 = light is on, 0 = light is off
  . x x -> 00 = 00:00-06:00, 01 = 06:00-08:00, 10 = 08:00-22:00, 11 = 22:00-00:00
```

### rules

These rules are the requirements. They are the base for the state machine:

```yaml
- if: motion is on light is off and time is between 08:00-24:00
  system-state: 010 || 011
  then: switch light on for 30m (lock)
```

```yaml
- if: motion is on and light is on and time is between 08:00-24:00
  system-state: 110 || 111
  then: change on time to 30m from now (lock)
```

```yaml
- if: motion is on and light is off and time is between 24:00-08:00
  system-state: 000 || 001
  then: do nothing
```

```yaml
- if: motion is on and light is on and time is between 24:00-08:00
  system-state: 100 || 101
  then: change on time to 15m from now (lock)
```

```yaml
- if: wall switch touchpad is on (touchpad pressed) and light is off
  system-state: 000 || 001 || 010 || 011
  then: change on time to 1h (will be overridden by motion events)
```

```yaml
- if: wall switch touchpad is on (touchpad pressed) and light is on
  system-state: 100 || 111 || 101 || 110
  then: change off time to 1h (will ignore motion events for this time)
```

### transitions

```mermaid
stateDiagram-v2
    [*] --> 000
    000 --> 000: motion detected
    000 --> 001: at 6 o'clock
    000 --> 100: manual switch
    001 --> 001: motion detected
    001 --> 010: at 8 o'clock
    001 --> 101: manual switch
    010 --> 011: at 22 o'clock
    010 --> 110: manual switch, motion detected
    011 --> 000: at midnight
    011 --> 111: manual switch, motion detected
    100 --> 000: manual switch, no motion
    100 --> 100: motion detected
    100 --> 101: at 6 o'clock
    101 --> 001: manual switch, no motion
    101 --> 101: motion detected
    101 --> 110: at 8 o'clock
    110 --> 010: manual switch, no motion
    110 --> 110: motion detected
    110 --> 111: at 22 o'clock
    111 --> 100: at midnight
    111 --> 011: manual switch, no motion
    111 --> 111: motion detected
```

### state machine

![light states office](https://storage.googleapis.com/techtales-public-images/node-red_office-light_state-mashine2.png "light states office")
