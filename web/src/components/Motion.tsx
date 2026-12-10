"use client";

import type { ReactNode } from "react";
import { motion, MotionConfig } from "motion/react";

const EASE: [number, number, number, number] = [0.22, 1, 0.36, 1];

export function MotionRoot({ children }: { children: ReactNode }) {
  return <MotionConfig reducedMotion="user">{children}</MotionConfig>;
}

export function HeroFade({
  children,
  delay = 0,
  y = 10,
  className,
}: {
  children: ReactNode;
  delay?: number;
  y?: number;
  className?: string;
}) {
  return (
    <motion.div
      initial={{ opacity: 0, y }}
      animate={{ opacity: 1, y: 0 }}
      transition={{ duration: 0.45, delay, ease: EASE }}
      className={className}
    >
      {children}
    </motion.div>
  );
}

export function Reveal({
  children,
  delay = 0,
  y = 18,
  className,
}: {
  children: ReactNode;
  delay?: number;
  y?: number;
  className?: string;
}) {
  return (
    <motion.div
      initial={{ opacity: 0, y }}
      whileInView={{ opacity: 1, y: 0 }}
      viewport={{ once: true, amount: 0.2 }}
      transition={{ duration: 0.5, delay, ease: EASE }}
      className={className}
    >
      {children}
    </motion.div>
  );
}

export function PressableLink({
  href,
  target,
  rel,
  className,
  children,
}: {
  href: string;
  target?: string;
  rel?: string;
  className?: string;
  children: ReactNode;
}) {
  return (
    <motion.a
      href={href}
      target={target}
      rel={rel}
      whileTap={{ scale: 0.98 }}
      transition={{ duration: 0.12 }}
      className={className}
    >
      {children}
    </motion.a>
  );
}
