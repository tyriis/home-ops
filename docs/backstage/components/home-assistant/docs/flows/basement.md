# basement light

Motion-driven light automation for the basement. Migrated from the Node-RED flow
of the same name ([ADR 0025](https://github.com/tyriis/home-ops/blob/main/docs/decisions/0025-deprecate-and-remove-node-red.md)).

## Entity and lock design

Earlier iterations had a few corner cases, therefore the automation uses a lock
from `locking-service` to prevent unwanted state transitions. The idea is to
block any state transition while the lock is active, and to refresh the lock
duration on a motion event.

### entities

This table lists all involved entities and the system they belong to:

| system          | entity                |
| --------------- | --------------------- |
| home-assistant  | group.motion_basement |
| home-assistant  | light.basement        |
| locking-service | basemente_light_on    |

### system-states

This table lists all system states:

| state | light | time        |
| ----- | ----- | ----------- |
| 00    | off   | 00:00-08:00 |
| 01    | off   | 08:00-00:00 |
| 10    | on    | 00:00-08:00 |
| 11    | on    | 08:00-00:00 |

The following yaml explains how the node encodes the state:

```yaml
state-encoding: |
  x   -> 1 = light is on, 0 = light is off
  . x -> 0 = 00:00-08:00, 01 = 08:00-00:00
```

### rules

These rules are the requirements. They are the base for the state machine:

```yaml
- if: motion is on and light is off and time is between 00:00-08:00 local time
  system-state: 00
  then: switch light on for 5 min (lock)
```

```yaml
- if: motion is on and light is off and time is between 08:00-00:00 local time
  system-state: 01
  then: switch light on for 15m (lock)
```

```yaml
- if: motion is on and light is on and time is between 00:00-08:00 local time
  system-state: 10
  then: change on time to 5m from now (lock)
```

```yaml
- if: motion is on and light is on and time is between 08:00-00:00 local time
  system-state: 11
  then: change on time to 15m from now (lock)
```

```yaml
- if: lock has expired and motion is off and light is on
  system-state: 10 | 11
  then: turn light off
```

### transitions

```mermaid
stateDiagram-v2
    [*] --> 00
    00 --> 01: motion detected
    00 --> 01: at 8 o'clock
    01 --> 00: at midnight
    01 --> 11: motion detected
    10 --> 00: no motion
    10 --> 10: motion detected
    10 --> 11: at 8 o'clock
    11 --> 01: no motion
    11 --> 10: at midnight
    11 --> 11: motion detected
```

### state machine

![light states basement](https://storage.googleapis.com/techtales-public-images/node-red_basement-light_state-mashine.png "light states basement")
