import logging
from fastapi import APIRouter, HTTPException, Query, Depends
from pydantic import BaseModel
from app.models.responses import PaginatedChats, PaginatedMessages
from app.services import chat_service
from app.routes.deps import get_current_user_id

logger = logging.getLogger(__name__)
router = APIRouter(prefix="/api", tags=["history"])


@router.get("/chats/{user_id}", response_model=PaginatedChats)
async def get_user_chats(
    user_id: str,
    page: int = Query(1, ge=1, description="Page number"),
    limit: int = Query(20, ge=1, le=100, description="Items per page"),
    current_user_id: str = Depends(get_current_user_id)
):
    """Get paginated list of chats for a user."""
    # Ensure user is only fetching their own chats
    if user_id != current_user_id:
        raise HTTPException(status_code=403, detail="Not authorized to access these chats")
        
    try:
        result = await chat_service.get_chats(user_id, page, limit)
        return PaginatedChats(**result)
    except Exception as e:
        logger.error(f"Get chats error: {e}")
        raise HTTPException(status_code=500, detail="Failed to load chats due to a server error.")


@router.get("/chats/{chat_id}/messages", response_model=PaginatedMessages)
async def get_chat_messages(
    chat_id: str,
    page: int = Query(1, ge=1),
    limit: int = Query(50, ge=1, le=200),
    current_user_id: str = Depends(get_current_user_id)
):
    """Get paginated messages for a specific chat."""
    # Verify ownership
    if not await chat_service.is_chat_owner(chat_id, current_user_id):
        raise HTTPException(status_code=403, detail="Not authorized to access this chat")
        
    try:
        result = await chat_service.get_messages(chat_id, page, limit)
        return PaginatedMessages(**result)
    except Exception as e:
        logger.error(f"Get messages error: {e}")
        raise HTTPException(status_code=500, detail="Failed to load messages due to a server error.")


@router.delete("/chats/{chat_id}")
async def delete_chat(chat_id: str, current_user_id: str = Depends(get_current_user_id)):
    """Delete a chat and all its messages."""
    # Verify ownership
    if not await chat_service.is_chat_owner(chat_id, current_user_id):
        raise HTTPException(status_code=403, detail="Not authorized to delete this chat")
        
    try:
        deleted = await chat_service.delete_chat(chat_id)
        if not deleted:
            raise HTTPException(status_code=404, detail="Chat not found")
        return {"status": "deleted", "chat_id": chat_id}
    except HTTPException:
        raise
    except Exception as e:
        logger.error(f"Delete chat error: {e}")
        raise HTTPException(status_code=500, detail="Failed to delete chat due to a server error.")


class UpdateMessageRequest(BaseModel):
    content: str


@router.patch("/chats/{chat_id}/messages/{message_id}")
async def edit_message(
    chat_id: str,
    message_id: str,
    body: UpdateMessageRequest,
    current_user_id: str = Depends(get_current_user_id),
):
    """Edit a user message, cancel any active stream, and soft-delete its reply and later messages."""
    text = body.content.strip()
    if not text:
        raise HTTPException(status_code=400, detail="Message content cannot be empty")
    res = await chat_service.edit_and_truncate(chat_id, message_id, text, current_user_id)
    if res.get("error") == "forbidden":
        raise HTTPException(status_code=403, detail="Not authorized to edit this message")
    if res.get("error") == "not_found":
        raise HTTPException(status_code=404, detail="Message not found")
    return {"status": "updated" if res.get("changed") else "unchanged", **res}


@router.delete("/chats/{chat_id}/messages/{message_id}")
async def unsend_message(
    chat_id: str,
    message_id: str,
    current_user_id: str = Depends(get_current_user_id),
):
    """Soft-delete a user message, its reply, and every later message; cancel any active stream."""
    res = await chat_service.unsend_and_truncate(chat_id, message_id, current_user_id)
    if res.get("error") == "forbidden":
        raise HTTPException(status_code=403, detail="Not authorized to delete this message")
    if res.get("error") == "not_found":
        raise HTTPException(status_code=404, detail="Message not found")
    return {"status": "deleted", **res}


class MessageFeedbackRequest(BaseModel):
    feedback: int


class ChatFolderRequest(BaseModel):
    folder: str | None = None


@router.post("/chats/{chat_id}/messages/{message_id}/feedback")
async def save_message_feedback(
    chat_id: str,
    message_id: str,
    body: MessageFeedbackRequest,
    current_user_id: str = Depends(get_current_user_id),
):
    """Persist thumbs up/down feedback (-1, 0, or 1) for a message."""
    if body.feedback not in (-1, 0, 1):
        raise HTTPException(status_code=422, detail="feedback must be -1, 0, or 1")
    res = await chat_service.set_message_feedback(chat_id, message_id, body.feedback, current_user_id)
    if res.get("error") == "forbidden":
        raise HTTPException(status_code=403, detail="Not authorized to rate this message")
    if res.get("error") == "not_found":
        raise HTTPException(status_code=404, detail="Message not found")
    return res


@router.patch("/chats/{chat_id}/folder")
async def update_chat_folder(
    chat_id: str,
    body: ChatFolderRequest,
    current_user_id: str = Depends(get_current_user_id),
):
    """Assign or clear a folder on a chat."""
    res = await chat_service.set_chat_folder(chat_id, body.folder, current_user_id)
    if res.get("error") == "forbidden":
        raise HTTPException(status_code=403, detail="Not authorized to update this chat")
    return res
