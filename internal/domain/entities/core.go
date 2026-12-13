// Package entities contains domain entities that are framework-independent.
// These entities represent the business logic and should not depend on any external frameworks.
package entities

import (
	"errors"
	"strings"
	"time"
)

// User represents a user in the domain
type User struct {
	ID              uint
	Name            string
	Designation     *string
	Email           string
	EmailVerifiedAt *time.Time
	Password        string
	RememberToken   *string
	FirstName       string
	LastName        string
	Phone           *string
	Address         *string
	Type            string
	CreatedAt       time.Time
	UpdatedAt       time.Time
	DeletedAt       *time.Time
}

// NewUser creates a new user after validating the required fields.
func NewUser(name, email, password string) (*User, error) {
	if err := validateEmail(email); err != nil {
		return nil, err
	}
	if err := validateName(name); err != nil {
		return nil, err
	}
	if err := validatePassword(password); err != nil {
		return nil, err
	}

	now := time.Now()
	return &User{
		Name:      name,
		Email:     email,
		Password:  password,
		Type:      "guest",
		CreatedAt: now,
		UpdatedAt: now,
	}, nil
}

// SetType updates the user role after validation.
func (u *User) SetType(t string) error {
	t = strings.ToLower(strings.TrimSpace(t))
	switch t {
	case "admin", "reviewer", "guest":
		u.Type = t
		u.UpdatedAt = time.Now()
		return nil
	default:
		return errors.New("invalid user type; must be admin, reviewer, or guest")
	}
}

// UpdateProfile updates the user's profile information.
func (u *User) UpdateProfile(firstName, lastName, phone, address string) {
	u.FirstName = firstName
	u.LastName = lastName
	u.Phone = &phone
	u.Address = &address
	u.Name = strings.TrimSpace(firstName + " " + lastName)
	u.UpdatedAt = time.Now()
}

// VerifyEmail marks the user's email as verified.
func (u *User) VerifyEmail() {
	now := time.Now()
	u.EmailVerifiedAt = &now
	u.UpdatedAt = now
}

// ChangePassword changes the password after validation.
func (u *User) ChangePassword(newPassword string) error {
	if err := validatePassword(newPassword); err != nil {
		return err
	}
	u.Password = newPassword
	u.UpdatedAt = time.Now()
	return nil
}

// GetFullName returns the user's trimmed display name.
func (u *User) GetFullName() string {
	return strings.TrimSpace(u.Name)
}

// IsValid reports whether the required user fields are present.
func (u *User) IsValid() bool {
	return u.Name != "" && u.Email != "" && u.Password != ""
}

func validateEmail(email string) error {
	if email == "" {
		return errors.New("email is required")
	}
	if !strings.Contains(email, "@") {
		return errors.New("invalid email format")
	}
	return nil
}

func validateName(name string) error {
	if name == "" {
		return errors.New("name is required")
	}
	if len(name) < 2 {
		return errors.New("name must be at least 2 characters")
	}
	return nil
}

func validatePassword(password string) error {
	if password == "" {
		return errors.New("password is required")
	}
	if len(password) < 8 {
		return errors.New("password must be at least 8 characters")
	}
	return nil
}

// PasswordResetToken represents a password reset token
type PasswordResetToken struct {
	Email     string
	Token     string
	CreatedAt time.Time
}
