import type { FastifyReply } from "fastify";

export class ApiError extends Error {
  constructor(
    public statusCode: number,
    public code: string,
    message: string,
  ) {
    super(message);
  }
}

export function sendError(reply: FastifyReply, error: unknown): void {
  if (error instanceof ApiError) {
    reply.code(error.statusCode).send({ code: error.code, message: error.message });
    return;
  }
  reply.code(500).send({ code: "internal_error", message: "服务器内部错误" });
}

