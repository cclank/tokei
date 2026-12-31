// 卡片顺序与 Mac 版 PanelView.toolCards(for:) 一致。
import { claudeCard } from "./claude";
import { codexCard } from "./codex";
import { geminiCard } from "./gemini";
import { grokBotCard, grokCard } from "./grok";
import { doubaoWorkCard } from "./doubaowork";
import { hermesCard } from "./hermes";
import { openclawCard } from "./openclaw";
import { opencodeCard } from "./opencode";
import { cursorCard, devinCard, kiroCard, minimaxCard, sub2apiCard, orcarouterCard, zaiCard, zedCard } from "./providerQuota";
import { qodercliCard, qodercliCNCard, qoderIdeCard, qoderworkCard } from "./qoder";
import { qwenworkCard } from "./qwenwork";
import type { CardSpec } from "./spec";
import {
  cmdcodeCard,
  reasonixCard,
  traeCLICard,
  copilotCard,
  codebuddyCard,
  deepseekHarnessCard,
  kimicodeCard,
  mimocodeCard,
  devecoCard,
  musecodeCard,
  piCard,
  primeAgentCard,
  qwencodeCard,
  workbuddyAICard,
  workbuddyCard,
  zcodeCard,
} from "./tokenUsage";

export const CARDS: CardSpec[] = [
  claudeCard,
  codexCard,
  geminiCard,
  cursorCard,
  zedCard,
  kiroCard,
  sub2apiCard,
  orcarouterCard,
  zaiCard,
  grokCard,
  grokBotCard,
  doubaoWorkCard,
  qoderIdeCard,
  qoderworkCard,
  qodercliCard,
  qodercliCNCard,
  hermesCard,
  zcodeCard,
  mimocodeCard,
  devecoCard,
  openclawCard,
  piCard,
  primeAgentCard,
  workbuddyCard,
  workbuddyAICard,
  codebuddyCard,
  deepseekHarnessCard,
  opencodeCard,
  qwencodeCard,
  qwenworkCard,
  devinCard,
  minimaxCard,
  kimicodeCard,
  musecodeCard,
  cmdcodeCard,
  reasonixCard,
  traeCLICard,
  copilotCard,
];
