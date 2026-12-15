package com.jamesstevens.epms.team.service;

import com.jamesstevens.epms.common.exception.ResourceNotFoundException;
import com.jamesstevens.epms.team.repository.TeamWorkspaceRepository;
import com.jamesstevens.epms.user.repository.UserRepository;
import java.util.Set;
import java.util.UUID;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.stereotype.Service;

/** Binds the session actor to each protected Team workspace read. */
@Service
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class TeamWorkspaceService {
    private static final int MAX_PAGE = 100;
    private static final int MAX_SEARCH = 200;
    private static final Set<String> STATUSES = Set.of("", "ACTIVE", "INACTIVE", "PENDING_SETUP", "ARCHIVED");
    private final TeamWorkspaceRepository workspaceRepository;
    private final UserRepository users;

    public TeamWorkspaceService(TeamWorkspaceRepository workspaceRepository, UserRepository users) {
        this.workspaceRepository = workspaceRepository;
        this.users = users;
    }

    public String directory(String search, String status, int limit, int offset) {
        UUID actor = TeamServiceSupport.actorId(users);
        validatePage(limit, offset);
        validateSearch(search);
        if (status == null || !STATUSES.contains(status)) {
            throw new IllegalArgumentException("Invalid Team status");
        }
        return TeamServiceSupport.execute(() -> workspaceRepository.directory(actor, search, status, limit, offset));
    }

    public String workspace(UUID team, int limit, int offset, String sort, boolean descending) {
        UUID actor = TeamServiceSupport.actorId(users);
        TeamServiceSupport.requireId(team);
        validatePage(limit, offset);
        if (!Set.of("LAST_NAME", "FIRST_NAME", "JOINED_AT").contains(sort)) {
            throw new IllegalArgumentException("Invalid membership sort");
        }
        String result = TeamServiceSupport.execute(() ->
                workspaceRepository.workspace(actor, team, limit, offset, sort, descending));
        if (result == null) {
            throw new ResourceNotFoundException("Team unavailable");
        }
        return result;
    }

    public String candidates(UUID team, String search, int limit, int offset) {
        UUID actor = TeamServiceSupport.actorId(users);
        TeamServiceSupport.requireId(team);
        validatePage(limit, offset);
        validateSearch(search);
        return TeamServiceSupport.execute(() -> workspaceRepository.candidates(actor, team, search, limit, offset));
    }

    private static void validatePage(int limit, int offset) {
        if (limit < 1 || limit > MAX_PAGE || offset < 0) {
            throw new IllegalArgumentException("Invalid Team page");
        }
    }

    private static void validateSearch(String search) {
        if (search == null || search.length() > MAX_SEARCH) {
            throw new IllegalArgumentException("Invalid Team search");
        }
    }
}
