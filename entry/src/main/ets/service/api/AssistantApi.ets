import { get, post, del, ApiResponse, getAuthSessionEpoch } from '../HttpClient'

import { AssistantAction, AssistantAskRequest, ServerAssistantReply } from '../../model/server/Contracts'

/** 助手回答的前端结构：不依赖后端字段名，避免字段缺失时渲染崩溃。 */
export class AssistantReply {
  answer: string = ''
  suggestions: string[] = []
  actions: AssistantAction[] = []
  source: string = 'LOCAL'
}

// Tab 切换会销毁聊天页。重进时等本次问答写入历史，不重复发问。
let pendingReply: Promise<ApiResponse<ServerAssistantReply>> | null = null
let pendingSession: number = -1

export async function askAssistantApi(question: string): Promise<AssistantReply | null> {
  const req: AssistantAskRequest = { question: question, history: [] }
  pendingSession = getAuthSessionEpoch()
  const request: Promise<ApiResponse<ServerAssistantReply>> = post<ServerAssistantReply>('/api/assistant/chat', req, false, 85000)
  pendingReply = request
  const resp: ApiResponse<ServerAssistantReply> = await request
  if (pendingReply === request) { pendingReply = null }
  if (resp.code !== 200 || resp.data === null || resp.data === undefined) {
    return null
  }
  return normalizeReply(resp.data)
}

function normalizeReply(data: ServerAssistantReply): AssistantReply {
  const reply: AssistantReply = new AssistantReply()
  reply.answer = typeof data.answer === 'string' ? data.answer : ''
  reply.suggestions = Array.isArray(data.suggestions)
    ? data.suggestions.filter((item: string) => typeof item === 'string').slice(0, 4) : []
  reply.actions = Array.isArray(data.actions)
    ? data.actions.filter((item: AssistantAction) => item !== null && typeof item.label === 'string'
      && typeof item.target === 'string' && item.label.trim() !== '').slice(0, 5) : []
  reply.source = data.source === 'AI' ? 'AI' : 'LOCAL'
  return reply
}

export interface AssistantTurn {
  question: string
  reply: AssistantReply
}

interface ServerAssistantTurn {
  question: string
  reply: ServerAssistantReply
}

export async function fetchAssistantHistory(): Promise<AssistantTurn[] | null> {
  const session: number = getAuthSessionEpoch()
  if (pendingSession === session && pendingReply !== null) {
    await pendingReply
    if (getAuthSessionEpoch() !== session) { return null }
  }
  const resp: ApiResponse<ServerAssistantTurn[]> = await get<ServerAssistantTurn[]>('/api/assistant/history', false)
  if (resp.code !== 200 || !Array.isArray(resp.data)) { return null }
  const turns: AssistantTurn[] = []
  for (const item of resp.data.slice(-10)) {
    if (item && typeof item.question === 'string' && item.reply && typeof item.reply.answer === 'string') {
      const turn: AssistantTurn = { question: item.question, reply: normalizeReply(item.reply) }
      turns.push(turn)
    }
  }
  return turns
}

export async function clearAssistantHistory(): Promise<boolean> {
  const resp: ApiResponse<string> = await del<string>('/api/assistant/history', false)
  return resp.code === 200
}
