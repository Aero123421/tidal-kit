// React 19.2 mutation host. Host instances remain independent of Wasm pointers.
// Reconciliation only edits this retained tree. Commit requests a future paint.
import React from "react";
import Reconciler from "react-reconciler";
import priorities from "react-reconciler/constants.js";
import { box, row, column, button, grid, modal, stack, progress, spacer, text, view } from "tidal-kit";

const { DefaultEventPriority, NoEventPriority, ConcurrentRoot } = priorities;
const noop = () => {};
const never = () => false;
const none = () => null;
const context = Object.freeze({});
const containers = new Map([
  ["tk-box", box], ["tk-row", row], ["tk-column", column],
  ["tk-grid", grid], ["tk-stack", stack], ["tk-modal", modal],
]);
const types = new Set([...containers.keys(), "tk-view", "tk-text", "tk-button", "tk-progress", "tk-spacer"]);

// React can also append an existing child to move it, e.g. keyed list reorder.
function remove(parent, child) {
  const i = parent.children.indexOf(child);
  if (i !== -1) parent.children.splice(i, 1);
}
function append(parent, child) {
  remove(parent, child);
  parent.children.push(child);
}
function insert(parent, child, before) {
  if (child === before) return;
  remove(parent, child);
  const index = parent.children.indexOf(before);
  if (index < 0) throw new Error("Missing React insertion anchor");
  parent.children.splice(index, 0, child);
}

const hide = n => { n.hidden = true; };
const show = n => { n.hidden = false; };
let priority = NoEventPriority;
const reconciler = Reconciler({
  rendererPackageName: "tidal-kit-react",
  rendererVersion: "2.1.0",
  isPrimaryRenderer: false,
  supportsMutation: true,
  supportsPersistence: false,
  supportsHydration: false,
  getRootHostContext: () => context,
  getChildHostContext: outer => outer,
  getPublicInstance: none,
  getInstanceFromNode: none,
  prepareForCommit: none,
  resetAfterCommit: root => root.dirty(),
  preparePortalMount: noop,
  createInstance(type, props) {
    if (!types.has(type)) throw new TypeError("Expected a Tidal Kit component, received " + type);
    return { type, props, children: [], hidden: false };
  },
  createTextInstance: value => ({ type: "#text", value, hidden: false }),
  appendInitialChild: (parent, child) => parent.children.push(child),
  finalizeInitialChildren: never,
  shouldSetTextContent: never,
  appendChild: append,
  appendChildToContainer: append,
  removeChild: remove,
  removeChildFromContainer: remove,
  insertBefore: insert,
  insertInContainerBefore: insert,
  commitTextUpdate: (node, _old, value) => { node.value = value; },
  commitUpdate: (node, _type, _old, props) => { node.props = props; },
  commitMount: noop,
  clearContainer: root => { root.children.length = 0; },
  resetTextContent: node => { node.children.length = 0; },
  hideInstance: hide,
  hideTextInstance: hide,
  unhideInstance: show,
  unhideTextInstance: show,
  detachDeletedInstance: noop,
  scheduleTimeout: setTimeout,
  cancelTimeout: clearTimeout,
  noTimeout: -1,
  supportsMicrotasks: true,
  scheduleMicrotask: queueMicrotask,
  getCurrentUpdatePriority: () => priority,
  setCurrentUpdatePriority: value => { priority = value; },
  resolveUpdatePriority: () => priority || DefaultEventPriority,
  shouldAttemptEagerTransition: never,
  maySuspendCommit: never,
  maySuspendCommitOnUpdate: never,
  maySuspendCommitInSyncRender: never,
  preloadInstance: () => true,
  startSuspendingCommit: noop,
  suspendInstance: noop,
  waitForCommitToBeReady: none,
  getSuspendedCommitReason: none,
  NotPendingTransition: null,
  HostTransitionContext: React.createContext(null),
  resetFormInstance: noop,
  trackSchedulerEvent: noop,
  resolveEventType: none,
  resolveEventTimeStamp: () => -1.1,
  bindToConsole: (method, args) => console[method].bind(console, ...args),
});

function convertChildren(parent, depth) {
  if (depth > 128) throw new RangeError("Tidal layout exceeds 128 levels");
  const result = [];
  for (const node of parent.children) {
    if (node.hidden) continue;
    if (node.type === "#text") {
      result.push(text(node.value));
      continue;
    }
    const { children: _children, ...options } = node.props;
    switch (node.type) {
      case "tk-button":
      case "tk-text": {
        let value = "";
        for (const part of node.children) {
          if (part.hidden) continue;
          if (part.type !== "#text") throw new TypeError("Text and Button accept only text and numbers");
          value += part.value;
        }
        result.push(node.type === "tk-button" ? button(value, options) : text(value, options));
        break;
      }
      case "tk-view": {
        if (node.children.length) throw new TypeError("View does not accept children");
        const { painter, ...layout } = options;
        result.push(view(painter, layout));
        break;
      }
      case "tk-progress": {
        const { value, ...style } = options;
        result.push(progress(value, style));
        break;
      }
      case "tk-spacer":
        result.push(spacer(options.flex));
        break;
      default: {
        const factory = containers.get(node.type);
        const branch = factory(options);
        branch.children = convertChildren(node, depth + 1);
        result.push(branch);
      }
    }
  }
  return result;
}

export function hostTree(root) {
  const children = convertChildren(root, 0);
  // One root element can set the background for the entire screen.
  if (children.length === 1) return children[0];
  return { kind: "column", options: {}, children };
}

export function createHost(root, onError) {
  const fiber = reconciler.createContainer(
    root, ConcurrentRoot, null, false, null, "tk-", onError, noop, onError, noop,
  );
  return {
    update(node) {
      reconciler.updateContainerSync(node, fiber, null, null);
      reconciler.flushSyncWork();
    },
    sync: callback => reconciler.flushSyncFromReconciler(callback),
    flushEffects: () => reconciler.flushPassiveEffects(),
    unmount() {
      reconciler.updateContainerSync(null, fiber, null, null);
      reconciler.flushSyncWork();
      reconciler.flushPassiveEffects();
    },
  };
}
