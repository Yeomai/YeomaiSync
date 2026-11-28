export type Attachment = {
  id: string;
  name: string;
  mime: string;
  size: number;
};

export type Message = {
  id: string;
  seq: number;
  text: string;
  attachments: Attachment[];
  createdAt: string;
};

export type Session = {
  id: string;
  expiresAt: string;
  deviceId: string | null;
  deviceName: string | null;
  platform: string | null;
  lastSeenAt: string | null;
};

export type SessionMetadata = {
  deviceId?: string | null;
  deviceName?: string | null;
  platform?: string | null;
};

export type UploadRecord = {
  id: string;
  originalName: string;
  mime: string;
  size: number;
  storedName: string;
  sha256: string;
  status: "pending" | "attached";
  createdAt: string;
};

