package com.jamesstevens.epms.user.service;

import com.jamesstevens.epms.security.service.EpmsAuthenticatedPrincipal;
import com.jamesstevens.epms.user.repository.EmployeeDirectoryRepository;
import java.util.UUID;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.web.multipart.MultipartFile;
import org.springframework.security.access.AccessDeniedException;
import org.springframework.security.core.Authentication;
import org.springframework.stereotype.Service;

/** Actor identity comes only from the authenticated session, never request parameters. */
@Service
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class EmployeeDirectoryService {
    private static final int MAX_SEARCH = 200;
    private static final int MAX_PAGE = 100;
    private static final String PHOTO_AUTHORIZED = "GRANTED";
    private final EmployeeDirectoryRepository repository;
    private final EmployeePhotoProcessor photoProcessor;

    public EmployeeDirectoryService(EmployeeDirectoryRepository repository, EmployeePhotoProcessor photoProcessor) {
        this.repository = repository;
        this.photoProcessor = photoProcessor;
    }

    public String directory(Authentication authentication, String search, int limit, int offset) {
        UUID actor = actorId(authentication);
        if (search == null || search.length() > MAX_SEARCH || limit < 1 || limit > MAX_PAGE || offset < 0) {
            throw new IllegalArgumentException("Invalid employee directory query");
        }
        return requireResult(repository.directory(actor, search, limit, offset));
    }

    public String filtered(Authentication authentication, String search, int limit, int offset,
            UUID department, String account) {
        UUID actor = actorId(authentication);
        if (search == null || search.length() > MAX_SEARCH || limit < 1 || limit > MAX_PAGE || offset < 0
                || !java.util.Set.of("ALL", "ACTIVE", "INACTIVE").contains(account)) {
            throw new IllegalArgumentException("Invalid employee directory query");
        }
        return requireResult(repository.filtered(actor, search, limit, offset, department, account));
    }

    public String archive(Authentication authentication, String search, int limit, int offset) {
        UUID actor = actorId(authentication);
        if (search == null || search.length() > MAX_SEARCH || limit < 1 || limit > MAX_PAGE || offset < 0) {
            throw new IllegalArgumentException("Invalid employee archive query");
        }
        return requireResult(repository.archive(actor, search, limit, offset));
    }

    public String actionInbox(Authentication authentication, int offset) {
        if (offset < 0) {
            throw new IllegalArgumentException("Invalid notification page");
        }
        return requireResult(repository.actionInbox(actorId(authentication), offset));
    }

    public String acknowledgeAction(Authentication authentication, UUID event) {
        return repository.acknowledgeAction(actorId(authentication), event);
    }

    public String self(Authentication authentication) {
        return requireResult(repository.self(actorId(authentication)));
    }

    public String officialOptions(Authentication authentication) {
        return requireResult(repository.officialOptions(actorId(authentication)));
    }

    public String editOfficial(Authentication authentication, UUID target, String body) {
        return repository.editOfficial(actorId(authentication), target, body);
    }

    public String changeDepartment(Authentication authentication, UUID target, long version,
            UUID department, String reason) {
        return repository.changeDepartment(actorId(authentication), target, version, department, reason);
    }

    public String changeJob(Authentication authentication, UUID target, long version, String job, String reason) {
        return repository.changeJob(actorId(authentication), target, version, job, reason);
    }

    public String departments(Authentication authentication) {
        return requireResult(repository.departments(actorId(authentication)));
    }

    public String saveDepartment(Authentication authentication, UUID target, String body) {
        return repository.saveDepartment(actorId(authentication), target, body);
    }

    public String personal(Authentication authentication, UUID target) {
        return requireResult(repository.personal(actorId(authentication), target));
    }

    public String editPersonal(Authentication authentication, UUID target, String body) {
        return repository.editPersonal(actorId(authentication), target, body);
    }

    public String changeHr(Authentication authentication, UUID target, Boolean enabled, String reason) {
        return repository.changeHr(actorId(authentication), target, enabled, reason);
    }

    public String provisioningAuthority(Authentication authentication) {
        return repository.provisioningAuthority(actorId(authentication));
    }

    public String identity(Authentication authentication, UUID target) {
        return requireResult(repository.identity(actorId(authentication), target));
    }

    public String editIdentity(Authentication authentication, UUID target, String body) {
        return repository.editIdentity(actorId(authentication), target, body);
    }

    public String savePhoto(Authentication authentication, UUID target, long version,
            boolean remove, MultipartFile photo) {
        UUID actor = actorId(authentication);
        String result = repository.photoAuthorization(actor, target);
        if (PHOTO_AUTHORIZED.equals(result)) {
            EmployeePhotoProcessor.Processed image = photoProcessor.process(photo, remove);
            byte[] content = image.content();
            // The protected SQL function uses NULL to represent absence or removal of a photograph.
            result = repository.savePhoto(actor, target, version, content.length == 0 ? null : content,
                    remove && image.failure() == null, image.failure());
        }
        return result;
    }

    public String corrections(Authentication authentication, UUID target, int offset) {
        return requireResult(repository.corrections(actorId(authentication), target, offset));
    }

    public String submitCorrection(Authentication authentication, UUID target, String body) {
        return repository.submitCorrection(actorId(authentication), target, body);
    }

    public String reviewCorrection(Authentication authentication, UUID target, UUID requestId, String body) {
        return repository.reviewCorrection(actorId(authentication), target, requestId, body);
    }

    public String correctionDetail(Authentication authentication, UUID target, UUID requestId) {
        return requireResult(repository.correctionDetail(actorId(authentication), target, requestId));
    }

    public String correctionInbox(Authentication authentication, int offset) {
        return requireResult(repository.correctionInbox(actorId(authentication), offset));
    }

    public String acknowledgeCorrection(Authentication authentication, UUID requestId) {
        return repository.acknowledgeCorrection(actorId(authentication), requestId);
    }

    private static UUID actorId(Authentication authentication) {
        if (authentication == null || !authentication.isAuthenticated()
                || !(authentication.getPrincipal() instanceof EpmsAuthenticatedPrincipal principal)) {
            throw new AccessDeniedException("Authenticated EPMS principal required");
        }
        return principal.userId();
    }

    private static String requireResult(String result) {
        if (result == null) {
            throw new AccessDeniedException("Employee information unavailable");
        }
        return result;
    }
}
