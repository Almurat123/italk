import { readFileSync, mkdirSync, writeFileSync } from 'node:fs';
import { resolve } from 'node:path';

const root = resolve(import.meta.dirname, '..');
const swift = readFileSync(resolve(root, 'apps/iOS/GenerativeUISkill.swift'), 'utf8');
const core = readFileSync(resolve(root, 'Packages/AgentRuntime/Sources/AgentRuntime/GenUICore.swift'), 'utf8');
const extract = name => {
    const match = core.match(new RegExp('public static let ' + name + ' = """\\n([\\s\\S]*?)\\n\\s*"""'));
    if (!match) throw new Error('Cannot find canonical design text: ' + name);
    return match[1].replace(/^    /gm, '');
};
const quality = extract('instruction');
const methods = extract('designMethods');
const match = swift.match(/static let instructions = #"""\n([\s\S]*?)\n\s*"""#/);
if (!match) throw new Error('Cannot find canonical generative UI instructions');
const header = `---
name: interactive-ui
description: Compose native visual explanations, charts, comparisons and local-only controls in iTalk answers.
version: 1.0.0
tags: [interface, visualization]
---

# iTalk interface on a remote task

The following component vocabulary is shared with iTalk on the phone. A send or tool action creates a visible follow-up task on this same computer. It does not execute the requested tool directly; the normal permissions and approvals still apply.

`;
const folder = resolve(root, 'remote/agent/skills/interactive-ui');
mkdirSync(folder, { recursive: true });
writeFileSync(resolve(folder, 'SKILL.md'), header + match[1].replace(/^    /gm, '') + '\n\n' + quality + '\n');
console.log('Updated remote interactive-ui skill from the iPhone specification.');

const tasteFolder = resolve(root, 'remote/agent/skills/design-taste-frontend');
mkdirSync(tasteFolder, { recursive: true });
const tasteHeader = `---
name: design-taste-frontend
description: Content-first visual design, scientific diagrams, art direction, interactive web engineering and quality.
version: 2.0.0
category: developer
tags: [frontend, design, taste, visualization, html, css]
---

`;
writeFileSync(resolve(tasteFolder, 'SKILL.md'), tasteHeader + methods + '\n\n' + quality + '\n');
console.log('Updated remote design-taste-frontend from the shared design methods.');

// Keep the computer agent's content-fetch policy in sync with iOS.
const policy = readFileSync(resolve(root, 'Packages/AgentRuntime/Sources/AgentRuntime/MainlandNetworkPolicy.swift'), 'utf8');
const domainList = policy.match(/public static let domains: \[String\] = \[([\s\S]*?)\n\s*\]/);
if (!domainList) throw new Error('Cannot find canonical mainland source domains');
const domains = Array.from(domainList[1].matchAll(/"([a-z0-9.-]+)"/g), match => match[1]);
if (!domains.length) throw new Error('Mainland source domains must not be empty');
writeFileSync(resolve(root, 'remote/agent/src/mainland-domains.json'), JSON.stringify(domains, null, 2) + '\n');
console.log('Updated remote mainland source policy.');
