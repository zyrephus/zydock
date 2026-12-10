"use client";

import Image from "next/image";
import { motion } from "motion/react";

const EASE: [number, number, number, number] = [0.22, 1, 0.36, 1];

const AGENTS = [
  { name: "Codex", icon: "/agents/codex.svg" },
  { name: "Claude Code", icon: "/agents/claude.svg" },
  { name: "Antigravity", icon: "/agents/antigravity.svg" },
  { name: "Grok", icon: "/agents/grok.svg" },
];

export function AgentGrid() {
  return (
    <div className="mt-8 grid grid-cols-2 border-t border-l border-neutral-200 bg-white">
      {AGENTS.map((agent, i) => (
        <motion.div
          key={agent.name}
          initial={{ opacity: 0, y: 8 }}
          whileInView={{ opacity: 1, y: 0 }}
          viewport={{ once: true, amount: 0.2 }}
          transition={{ duration: 0.4, delay: 0.05 * i, ease: EASE }}
          whileHover="hovered"
          className="group relative flex cursor-default items-center gap-2.5 overflow-hidden border-r border-b border-neutral-200 bg-white px-3 py-3 text-neutral-900 transition-colors duration-200 hover:bg-neutral-950 hover:text-white selection:bg-white selection:text-neutral-950"
        >
          <motion.span
            variants={{
              hovered: { scale: 1.06 },
            }}
            transition={{ duration: 0.18, ease: EASE }}
            className="inline-flex shrink-0"
          >
            <Image
              src={agent.icon}
              alt=""
              width={18}
              height={18}
              className="h-[18px] w-[18px] transition-[filter] duration-200 group-hover:invert"
            />
          </motion.span>
          <span className="text-sm font-medium">{agent.name}</span>
        </motion.div>
      ))}
    </div>
  );
}
