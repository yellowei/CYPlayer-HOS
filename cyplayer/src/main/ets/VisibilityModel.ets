/*
 * Task 4.2 (D10) — the visibility model, the 可见性驱动策略 requirement's core.
 *
 * Pure (imports nothing — the house split: the model is tested here, the list component's
 * wiring rides with the demo).  The list component feeds it through the framework's
 * visible-item callbacks — the spec pins the criterion to the LazyForEach visible set (NOT
 * "fully visible", NOT "any pixel visible").  The model emits enter/leave on the AND-edge
 * only: nested lists take the intersection of inner and outer (the source project's carrier
 * semantics — a player in the inner list is visible only while both its inner item AND the
 * outer cell carrying it are); non-nested players have no parent and answer to their own
 * state alone.  Edge-triggered: the spec's 20-frames-visible scenario emits exactly one enter.
 *
 * The library does not force a policy (the spec): the integrator decides play/stop from these
 * events — which is also why the survival boundary lives in the instance, not here.
 */

export type VisibilityCb = (id: number, enter: boolean) => void;

export class VisibilityModel {
  private state = new Map<number, boolean>();   /* the framework's per-item visible flag */
  private parent = new Map<number, number>();   /* nested: the carrier cell's id (D10) */
  private last = new Map<number, boolean>();    /* the last AND-state we announced */
  private players = new Set<number>();          /* the slots events are emitted for — carrier
                                                 * cells feed the AND but are not players (the
                                                 * spec's events are the player's) */
  cb: VisibilityCb | null = null;

  /* Mark a slot as a player — the only ids the model announces. */
  register(id: number): void {
    this.players.add(id);
  }

  /* The nested link: a player slot whose visibility is the AND of its own state and its
   * carrier cell's.  Set once at wiring time (it registers the slot — the child is the
   * player); re-evaluates immediately. */
  setParent(id: number, parentId: number): void {
    this.players.add(id);
    this.parent.set(id, parentId);
    this.eval(id);
  }

  /* The framework's appear/disappear callback lands here (the list component's thin wiring). */
  setVisible(id: number, visible: boolean): void {
    this.state.set(id, visible);
    this.eval(id);
    /* A carrier cell's flip moves every player it carries (the intersection the spec demands). */
    this.state.forEach((_v: boolean, k: number) => {
      if (this.parent.get(k) === id)
        this.eval(k);
    });
  }

  private andState(id: number): boolean {
    const self = this.state.get(id) ?? false;
    const p = this.parent.get(id);
    if (p === undefined)
      return self;                       /* non-nested: own state alone (outer defaults in) */
    return self && (this.state.get(p) ?? false);
  }

  private eval(id: number): void {
    const now = this.andState(id);
    const was = this.last.get(id);
    const announce = this.players.has(id);      /* carrier cells track, never announce */
    if (was === undefined) {
      /* First sight: visible from the start is an enter (the integrator's play-on-enter policy
       * must see it); invisible from the start is not an edge. */
      if (now && announce && this.cb)
        this.cb(id, true);
      this.last.set(id, now);
      return;
    }
    if (was === now)
      return;                            /* edge only — the spec's no-repeat rule */
    this.last.set(id, now);
    if (announce && this.cb)
      this.cb(id, now);
  }
}
