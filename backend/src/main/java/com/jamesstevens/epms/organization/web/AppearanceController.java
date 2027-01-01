package com.jamesstevens.epms.organization.web;

import com.jamesstevens.epms.organization.service.AppearanceService;
import com.jamesstevens.epms.organization.service.LogoPngValidator;
import com.jamesstevens.epms.project.web.ProjectStrictRequest;
import jakarta.validation.Valid;
import jakarta.validation.constraints.Min;
import jakarta.validation.constraints.NotBlank;
import jakarta.validation.constraints.NotNull;
import jakarta.validation.constraints.Pattern;
import jakarta.validation.constraints.Size;
import java.io.IOException;
import java.io.InputStream;
import java.util.function.Function;
import java.util.function.Supplier;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.http.CacheControl;
import org.springframework.http.HttpHeaders;
import org.springframework.http.MediaType;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.DeleteMapping;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.PutMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;
import org.springframework.web.multipart.MultipartFile;

@RestController
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public final class AppearanceController {
    private static final String PREFERENCES_PATH = "/api/settings/appearance";
    private static final String BRANDING_PATH = "/api/organization/branding";
    private static final String LOGO_PATH = BRANDING_PATH + "/logo";
    private final Supplier<String> readPreferences;
    private final Function<AppearanceRequest, String> updatePreferences;
    private final Supplier<String> readBranding;
    private final Supplier<String> readDisplayBranding;
    private final Supplier<byte[]> readDisplayLogo;
    private final Function<ApplicationNameRequest, String> updateApplicationName;
    private final Supplier<byte[]> readLogo;
    private final Function<byte[], String> uploadLogo;
    private final Supplier<String> removeLogo;

    public AppearanceController(AppearanceService service) {
        this.readPreferences = service::readPreferences;
        this.updatePreferences = request -> service.updatePreferences(
                request.version(), request.theme(), request.density(), request.sidebar());
        this.readBranding = service::readBranding;
        this.readDisplayBranding = service::displayBranding;
        this.readDisplayLogo = service::displayLogo;
        this.updateApplicationName = request -> service.updateApplicationName(
                request.version(), request.applicationName());
        this.readLogo = service::logo;
        this.uploadLogo = service::uploadLogo;
        this.removeLogo = service::removeLogo;
    }

    public record AppearanceRequest(@NotNull @Min(0) Long version,
                                    @NotNull @Pattern(regexp = "SYSTEM|LIGHT|DARK") String theme,
                                    @NotNull @Pattern(regexp = "COMFORTABLE|COMPACT") String density,
                                    @NotNull @Pattern(regexp = "EXPANDED|COLLAPSED") String sidebar)
            implements ProjectStrictRequest { }

    @GetMapping(value = PREFERENCES_PATH, produces = MediaType.APPLICATION_JSON_VALUE)
    public ResponseEntity<String> preferences() {
        return json(readPreferences.get());
    }

    @PutMapping(value = PREFERENCES_PATH, consumes = MediaType.APPLICATION_JSON_VALUE,
            produces = MediaType.APPLICATION_JSON_VALUE)
    public ResponseEntity<String> savePreferences(@Valid @RequestBody AppearanceRequest request) {
        return json(updatePreferences.apply(request));
    }

    public record ApplicationNameRequest(@NotNull @Min(0) Long version,
                                         @NotBlank @Size(max = 100) String applicationName)
            implements ProjectStrictRequest { }

    @PutMapping(value = BRANDING_PATH, consumes = MediaType.APPLICATION_JSON_VALUE,
            produces = MediaType.APPLICATION_JSON_VALUE)
    public ResponseEntity<String> saveApplicationName(@Valid @RequestBody ApplicationNameRequest request) {
        return json(updateApplicationName.apply(request));
    }

    @GetMapping(value = BRANDING_PATH, produces = MediaType.APPLICATION_JSON_VALUE)
    public ResponseEntity<String> branding() {
        return json(readBranding.get());
    }

    @GetMapping(value = "/api/branding/display", produces = MediaType.APPLICATION_JSON_VALUE)
    public ResponseEntity<String> displayBranding() {
        return json(readDisplayBranding.get());
    }

    @GetMapping(value = "/api/branding/display/logo", produces = MediaType.IMAGE_PNG_VALUE)
    public ResponseEntity<byte[]> displayLogo() {
        return png(readDisplayLogo.get());
    }

    @GetMapping(value = LOGO_PATH, produces = MediaType.IMAGE_PNG_VALUE)
    public ResponseEntity<byte[]> logo() {
        return png(readLogo.get());
    }

    private static ResponseEntity<byte[]> png(byte[] content) {
        return ResponseEntity.ok().cacheControl(CacheControl.noStore())
                .header(HttpHeaders.CONTENT_DISPOSITION, "inline; filename=organization-logo.png")
                .header("X-Content-Type-Options", "nosniff")
                .contentType(MediaType.IMAGE_PNG).body(content);
    }

    @PostMapping(value = LOGO_PATH, consumes = MediaType.MULTIPART_FORM_DATA_VALUE,
            produces = MediaType.APPLICATION_JSON_VALUE)
    public ResponseEntity<String> upload(@RequestParam("file") MultipartFile file) {
        if (file.isEmpty() || file.getSize() > LogoPngValidator.MAX_BYTES) {
            throw new IllegalArgumentException("Invalid organization logo size");
        }
        try (InputStream input = file.getInputStream()) {
            return json(uploadLogo.apply(input.readNBytes(LogoPngValidator.MAX_BYTES + 1)));
        } catch (IOException exception) {
            throw new IllegalArgumentException("Unable to read organization logo", exception);
        }
    }

    @DeleteMapping(value = LOGO_PATH, produces = MediaType.APPLICATION_JSON_VALUE)
    public ResponseEntity<String> remove() {
        return json(removeLogo.get());
    }

    private static ResponseEntity<String> json(String body) {
        return ResponseEntity.ok().cacheControl(CacheControl.noStore())
                .contentType(MediaType.APPLICATION_JSON).body(body);
    }
}
