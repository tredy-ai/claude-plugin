// Tredy's rule evaluator: one action and one organization's rules in, one decision out. No network, no file access.
// Generated file, don't edit. How to rebuild it is in README.md.
// Built with bun 1.4.4 from the Tredy server at commit 6e43e0ee4f2cdd07d922c7cc66a78e624fae1b40:
//   bun build src/services/policy/evaluate.ts --target=browser --format=cjs
var __defProp = Object.defineProperty;
var __getOwnPropNames = Object.getOwnPropertyNames;
var __getOwnPropDesc = Object.getOwnPropertyDescriptor;
var __hasOwnProp = Object.prototype.hasOwnProperty;
function __accessProp(key) {
  return this[key];
}
var __toCommonJS = (from) => {
  var entry = (__moduleCache ??= new WeakMap).get(from), desc;
  if (entry)
    return entry;
  entry = __defProp({}, "__esModule", { value: true });
  if (from && typeof from === "object" || typeof from === "function") {
    for (var key of __getOwnPropNames(from))
      if (!__hasOwnProp.call(entry, key))
        __defProp(entry, key, {
          get: __accessProp.bind(from, key),
          enumerable: !(desc = __getOwnPropDesc(from, key)) || desc.enumerable
        });
  }
  __moduleCache.set(from, entry);
  return entry;
};
var __moduleCache;
var __returnValue = (v) => v;
function __exportSetter(name, newValue) {
  this[name] = __returnValue.bind(null, newValue);
}
var __export = (target, all) => {
  for (var name in all)
    __defProp(target, name, {
      get: all[name],
      enumerable: true,
      configurable: true,
      set: __exportSetter.bind(all, name)
    });
};

// src/services/policy/evaluate.ts
var exports_evaluate = {};
__export(exports_evaluate, {
  evaluate: () => evaluate
});
module.exports = __toCommonJS(exports_evaluate);

// src/services/policy/catalog/word_map.ts
var WORD_MAP = {
  dataCategories: {
    pii: "personal",
    personal_data: "personal",
    personal_information: "personal",
    personally_identifiable_information: "personal",
    phi: "health",
    health_data: "health",
    medical: "health",
    protected_health_information: "health",
    pci: "payment_card",
    card: "payment_card",
    credit_card: "payment_card",
    cardholder_data: "payment_card",
    secret: "secrets",
    credential: "secrets",
    credentials: "secrets",
    password: "secrets",
    passwords: "secrets",
    api_key: "secrets",
    api_keys: "secrets",
    token: "secrets",
    tokens: "secrets",
    private_key: "secrets",
    customer_or_contract: "contract",
    contracts: "contract",
    contract_data: "contract",
    financial_data: "financial",
    financials: "financial",
    code: "source_code",
    confidential_data: "confidential",
    internal_only: "confidential",
    customer_confidential: "confidential",
    restricted: "confidential"
  },
  decisions: {
    warn: "monitor",
    flag: "monitor",
    log: "monitor",
    hold: "approve",
    ask: "approve",
    review: "approve",
    require_approval: "approve",
    approval_required: "approve",
    escalate: "approve",
    redact: "approve",
    deny: "block",
    denied: "block",
    blocked: "block"
  },
  destinationClasses: {
    external_ai: "ai_vendor",
    coding_agent: "ai_vendor",
    "claude-code": "ai_vendor",
    public_ai: "ai_vendor",
    saas: "external_vendor",
    identity_provider: "external_vendor",
    public_web: "external_vendor",
    unknown_vendor: "external_vendor",
    external: "external_vendor",
    third_party: "external_vendor",
    storage: "external_vendor",
    browser_extension: "external_vendor"
  },
  requires: {
    owner_approval: "approval",
    access_approval: "approval",
    change_approval: "approval",
    license_approval: "approval"
  }
};
function strip(word) {
  return word.toLowerCase().replace(/[\s_-]+/g, "");
}
function byStrippedWord(section) {
  const lines = Object.entries(WORD_MAP[section]);
  return new Map([
    ...lines.map(([, key]) => [strip(key), key]),
    ...lines.map(([word, key]) => [strip(word), key])
  ]);
}
var STRIPPED = {
  dataCategories: byStrippedWord("dataCategories"),
  decisions: byStrippedWord("decisions")
};
function toCatalogWord(section, word) {
  const trimmed = word.trim();
  const stripped = STRIPPED[section];
  if (stripped)
    return stripped.get(strip(trimmed)) ?? trimmed.toLowerCase().replace(/[\s-]+/g, "_");
  const words = WORD_MAP[section];
  return Object.hasOwn(words, trimmed) ? words[trimmed] : trimmed;
}

// src/services/policy/decision_ranking.ts
var ENGINE_DECISIONS = [
  "allow",
  "monitor",
  "approve",
  "block"
];
class UnknownDecisionError extends Error {
  word;
  constructor(word, vocabulary) {
    super(`Unknown ${vocabulary} decision word: ${String(word)}`);
    this.name = "UnknownDecisionError";
    this.word = word;
  }
}
function indexOfWord({
  words,
  word,
  vocabulary
}) {
  const index = typeof word === "string" ? words.indexOf(word) : -1;
  if (index === -1)
    throw new UnknownDecisionError(word, vocabulary);
  return index;
}
function decisionRank(decision) {
  return indexOfWord({
    words: ENGINE_DECISIONS,
    word: decision,
    vocabulary: "engine"
  });
}
function engineDecisionOf(stored) {
  const word = toCatalogWord("decisions", stored);
  return ENGINE_DECISIONS.find((each) => each === word);
}
function strictest(decisions) {
  let best = 0;
  for (const decision of decisions)
    best = Math.max(best, decisionRank(decision));
  return ENGINE_DECISIONS[best];
}

// src/services/policy/model.ts
function membersOf(members) {
  return Object.keys(members);
}
var ALL_CHANNELS = membersOf({
  browser_extension: true,
  api_gateway: true,
  claude_code: true,
  mcp: true,
  connector: true
});
var BUNDLE_SCHEMA_VERSION = 3;
var RULE_MODES = membersOf({
  off: true,
  watch: true,
  preview: true,
  enforce: true
});
var SCOPE_TYPES = membersOf({
  org: true,
  department: true,
  agent: true,
  service: true
});
var RULE_KINDS = membersOf({
  action: true,
  settings: true,
  scan: true,
  deadline: true,
  sequence: true,
  total: true,
  meaning: true
});
var ACTOR_TYPES = membersOf({
  person: true,
  ai_agent: true,
  service_account: true,
  vendor: true
});
var RULE_SOURCE_KINDS = membersOf({
  compiled_obligation: true,
  standing: true,
  policy_pack: true,
  builtin: true,
  ltc: true,
  business_policy: true,
  ai_tools_inventory: true,
  contract: true,
  questionnaire: true,
  admin: true
});
var READING_STATUSES = membersOf({
  confirmed: true,
  needs_review: true
});
var CONDITION_SUBJECTS = membersOf({
  source: true,
  destination: true,
  actor: true,
  change: true
});
var ON_UNKNOWN_DECISIONS = membersOf({
  monitor: true,
  approve: true,
  block: true
});
var CHANNEL_ALIASES = new Map([
  ["browser_extension", "browser_extension"],
  ["api_gateway", "api_gateway"],
  ["gateway", "api_gateway"],
  ["api", "api_gateway"],
  ["edge", "api_gateway"],
  ["claude_code", "claude_code"],
  ["claudecode", "claude_code"],
  ["claude", "claude_code"],
  ["mcp", "mcp"],
  ["mcp_server", "mcp"],
  ["connector", "connector"],
  ["connectors", "connector"]
]);
var ACTION_ALIASES = new Map([
  ["prompt_submit", ["submit", "send", "ai_prompt"]],
  ["ai_prompt", ["submit", "send", "prompt_submit"]],
  ["send", ["submit"]],
  ["submit", ["send"]],
  ["form_submit", ["submit"]],
  ["login_submit", ["submit", "login"]]
]);
var CODING_AGENT_DESTINATIONS = new Set(["claude-code"]);
var DESTINATION_ALIASES = new Map([
  ["coding_agent", ["external_ai"]]
]);
var DATA_CATEGORY_TOKENS = new Map([
  ["pci", "pci"],
  ["paymentcard", "pci"],
  ["secrets", "secrets"],
  ["secret", "secrets"],
  ["credential", "secrets"],
  ["confidential", "confidential"],
  ["customerorcontract", "confidential"],
  ["phi", "phi"],
  ["health", "phi"],
  ["pii", "pii"],
  ["personal", "pii"]
]);
var CONNECTOR_DATA_CATEGORIES = new Map([
  ["customerorcontract", ["pii", "contract"]],
  ["pii", ["pii"]],
  ["secrets", ["secrets"]],
  ["financial", ["financial"]],
  ["phi", ["health"]],
  ["health", ["health"]],
  ["paymentcard", ["payment_card"]],
  ["pci", ["payment_card"]]
]);
function asString(value, fallback = "") {
  return typeof value === "string" && value.trim() ? value.trim() : fallback;
}
function present(value) {
  return value !== undefined && value !== null;
}
var ISO_INSTANT = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(?:\.(\d{1,3}))?(?:Z|([+-])(\d{2}):(\d{2}))$/;
function isoInstantMs(text) {
  const match = ISO_INSTANT.exec(text);
  if (!match)
    return null;
  const [year, month, day, hour, minute, second] = match.slice(1, 7).map(Number);
  const wall = new Date(0);
  wall.setUTCFullYear(year, month - 1, day);
  wall.setUTCHours(hour, minute, second, Number((match[7] ?? "").padEnd(3, "0")));
  const exists = wall.getUTCFullYear() === year && wall.getUTCMonth() === month - 1 && wall.getUTCDate() === day && wall.getUTCHours() === hour && wall.getUTCMinutes() === minute && wall.getUTCSeconds() === second;
  const offsetHours = Number(match[9] ?? 0);
  const offsetMinutes = Number(match[10] ?? 0);
  if (!exists || offsetHours > 23 || offsetMinutes > 59)
    return null;
  const sign = match[8] === "-" ? -1 : 1;
  return wall.getTime() - sign * (offsetHours * 60 + offsetMinutes) * 60000;
}
function epochMs(value) {
  if (value instanceof Date) {
    const time = value.getTime();
    return Number.isFinite(time) ? time : null;
  }
  return typeof value === "string" ? isoInstantMs(value) : null;
}
function rowId(value) {
  if (typeof value !== "number")
    return null;
  return Number.isSafeInteger(value) && value > 0 ? value : null;
}
function isPositiveId(value) {
  return rowId(value) !== null;
}
function isApprovedAtCurrentVersion(rule) {
  return present(rule.version) && rule.approval?.version === rule.version;
}
function isOneOf(value, allowed) {
  return typeof value === "string" && allowed.includes(value);
}
function isRuleKind(value) {
  return isOneOf(value, RULE_KINDS);
}
function actionSatisfiesRule(action, ruleActions) {
  if (!ruleActions.length || ruleActions.includes("any") || ruleActions.includes(action))
    return true;
  return (ACTION_ALIASES.get(action) ?? []).some((alias) => ruleActions.includes(alias));
}
function destinationCategory(destination) {
  const value = destination.toLowerCase();
  if (CODING_AGENT_DESTINATIONS.has(value.trim()))
    return "coding_agent";
  if (/\b(chatgpt|openai|claude|anthropic|gemini|copilot|perplexity|poe|grok|deepseek)\b/.test(value))
    return "external_ai";
  if (/\b(okta|auth0|oauth|authorize|login|accounts\.google|microsoftonline)\b/.test(value))
    return "identity_provider";
  if (/\b(salesforce|hubspot|slack|notion|jira|linear|airtable)\b/.test(value))
    return "saas";
  if (!value)
    return "unknown_vendor";
  return "public_web";
}
function destinationSatisfiesRule({
  category,
  domain,
  ruleDestinations
}) {
  const trimmed = asString(category);
  if (!ruleDestinations.length || ruleDestinations.includes("any") || ruleDestinations.includes(trimmed))
    return true;
  if ((DESTINATION_ALIASES.get(trimmed) ?? []).some((alias) => ruleDestinations.includes(alias)))
    return true;
  return ruleDestinations.includes(asString(domain));
}
function stripCategory(value) {
  return value.toLowerCase().replace(/[\s_-]+/g, "");
}
function normalizeDataCategory(value) {
  const stripped = stripCategory(value);
  return DATA_CATEGORY_TOKENS.get(stripped) ?? stripped;
}
function assertSupportedBundleSchema(value) {
  if (value !== BUNDLE_SCHEMA_VERSION)
    throw new TypeError("Unsupported policy bundle schemaVersion");
}

// src/services/policy/evaluate.ts
function factsOf(event, bundle, now) {
  const host = event.destination ?? "";
  const lowerHost = host.toLowerCase();
  const sanctioned = bundle.sanctionedInstances.some((pattern) => lowerHost.includes(pattern.toLowerCase()));
  return {
    event,
    host,
    category: destinationCategory(host),
    instance: event.destinationInstance || (sanctioned ? "sanctioned" : "unsanctioned"),
    dataTokens: event.dataCategories.map(normalizeDataCategory),
    now
  };
}
function scopeMatches(scope, actor) {
  switch (scope.type) {
    case "department":
      return !!scope.id && actor?.departmentId === scope.id;
    case "agent":
      return actor?.type === "ai_agent" && actor.id === scope.id;
    case "service":
      return actor?.type === "service_account" && actor.id === scope.id;
    default:
      return true;
  }
}
function exceptionApplies(exception, { event, host, instance, dataTokens, now }) {
  if (!(Date.parse(exception.expiresAt) > now))
    return false;
  if (exception.departmentId && exception.departmentId !== event.actor?.departmentId)
    return false;
  const criteria = [
    exception.action === undefined || exception.action === event.action,
    exception.instance === undefined || exception.instance === instance,
    exception.dataCategory === undefined || dataTokens.includes(normalizeDataCategory(exception.dataCategory)),
    exception.host === undefined || host.toLowerCase().includes(exception.host.toLowerCase())
  ];
  const hasCriterion = [
    exception.action,
    exception.instance,
    exception.dataCategory,
    exception.host
  ].some((criterion) => criterion !== undefined);
  return hasCriterion && criteria.every(Boolean);
}
function ruleApplies(rule, facts) {
  const { event } = facts;
  const ruleTokens = rule.dataCategories.map(normalizeDataCategory);
  return rule.channels.includes(event.channel) && actionSatisfiesRule(event.action, rule.actions) && destinationSatisfiesRule({
    category: facts.category,
    domain: facts.host,
    ruleDestinations: rule.destinations
  }) && (!ruleTokens.length || ruleTokens.includes("any") || ruleTokens.some((token) => facts.dataTokens.includes(token))) && (rule.instance === "any" || rule.instance === facts.instance) && scopeMatches(rule.scope, event.actor) && !rule.exceptions.some((exception) => exceptionApplies(exception, facts));
}
function ruleLabel(rule) {
  return isPositiveId(rule.id) ? `rule ${rule.id}` : "a rule without a valid id";
}
function checkRule(rule, organizationId) {
  if (rule.organizationId !== organizationId)
    throw new TypeError(`${ruleLabel(rule)} isn't in the bundle's organization`);
  if (!isRuleKind(rule.kind))
    throw new TypeError(`${ruleLabel(rule)} has an unknown kind`);
  if (!RULE_MODES.includes(rule.mode))
    throw new TypeError(`${ruleLabel(rule)} has an unknown mode`);
  if (rule.mode === "preview" && epochMs(rule.previewUntil) === null)
    throw new TypeError(`${ruleLabel(rule)} is in preview without a readable date`);
  if (typeof rule.instance !== "string" || !rule.instance)
    throw new TypeError(`${ruleLabel(rule)} needs a non-empty instance word`);
  if (!SCOPE_TYPES.includes(rule.scope.type))
    throw new TypeError(`${ruleLabel(rule)} has an unknown scope type`);
}
function roleAt(rule, now) {
  if (rule.mode === "off")
    return "ignored";
  if (rule.mode === "watch")
    return "watches";
  if (!isApprovedAtCurrentVersion(rule))
    return "ignored";
  const until = rule.mode === "preview" ? epochMs(rule.previewUntil) : null;
  return until !== null && now < until ? "watches" : "decides";
}
function toMatch(rule, role) {
  const decision = engineDecisionOf(rule.decision);
  if (!decision && role === "decides")
    throw new TypeError(`${ruleLabel(rule)} has an unknown decision`);
  return {
    ruleId: rule.id,
    ruleVersion: rule.version,
    decision: decision ?? rule.decision,
    mode: rule.mode,
    obligationId: rule.obligationId,
    ...decision ? {} : { diagnostic: "decision_unranked" }
  };
}
var evaluate = (event, bundle, facts, now) => {
  assertSupportedBundleSchema(bundle.schemaVersion);
  if (!isPositiveId(bundle.organizationId))
    throw new TypeError("the bundle's organizationId must be a positive safe integer");
  if (!Array.isArray(bundle.rules))
    throw new TypeError("the bundle's rules must be an array");
  if (!ALL_CHANNELS.includes(event.channel))
    throw new TypeError("evaluate() needs a known channel");
  if (!Number.isFinite(now))
    throw new TypeError("evaluate() needs a finite time");
  const matchFacts = factsOf(event, bundle, now);
  const matches = [];
  const shadowMatches = [];
  let rulesConsidered = 0;
  for (const rule of bundle.rules) {
    checkRule(rule, bundle.organizationId);
    const role = roleAt(rule, now);
    if (role === "ignored" || rule.kind !== "action")
      continue;
    rulesConsidered += 1;
    if (!ruleApplies(rule, matchFacts))
      continue;
    (role === "decides" ? matches : shadowMatches).push(toMatch(rule, role));
  }
  matches.sort((left, right) => decisionRank(right.decision) - decisionRank(left.decision));
  return {
    decision: strictest(matches.map((match) => match.decision)),
    decidingRuleId: matches[0]?.ruleId ?? null,
    ruleVersion: matches[0]?.ruleVersion ?? null,
    matches,
    shadowMatches,
    rulesConsidered,
    bundleHash: bundle.hash,
    catalogVersion: bundle.catalogVersion
  };
};
